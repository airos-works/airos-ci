#!/usr/bin/env python3
"""Collect app_server's packaged font metadata on a disposable boot.

The package inodes and timestamps used as cache keys only exist once the
image is complete. Boot a private copy, then add just the cache to the
original BFS volume. No first-boot scripts or guest state are published.
"""

import argparse
import hashlib
import importlib.util
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time


spec = importlib.util.spec_from_file_location("release_feed",
    Path(__file__).with_name("release-feed.py"))
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)

CACHE = "system/cache/app_server_font_metadata"
JOB = """job x-vnd.airos-font-cache {
    launch /bin/sh /boot/home/export-font-cache
    on initial_volumes_mounted
}
"""
# Only write to the otherwise empty QEMU disk bearing this run's nonce.
# FontMetadataCache::Save publishes the complete file by atomic rename.
RUNNER = """#!/bin/sh
set -e
exec >/dev/dprintf 2>&1
disk=/dev/disk/nvme/0/raw
cache=/boot/@CACHE@
until [ -s "$cache" ] && [ -e "$disk" ]; do sleep 1; done
[ "$(head -c 32 "$disk")" = "@NONCE@" ] || exit 1
size=$(wc -c < "$cache")
hash=$(sha256sum "$cache")
dd if="$cache" of="$disk" bs=65536 conv=notrunc
sync
echo "FONT-CACHE-READY $size ${hash%% *}"
"""
MAX_SIZE = 4 * 1024 * 1024


def emulator(arch, boot, output, log):
    common = ["-m", "4096", "-smp", "4", "-display", "none", "-nic", "none",
        "-no-reboot", "-serial", "file:" + str(log),
        "-drive", f"if=none,id=data,format=raw,file={output}",
        "-device", "nvme,serial=fontcache,drive=data"]
    if arch == "x86_64":
        return ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host",
            "-drive", f"if=ide,index=0,format=raw,file={boot}", *common]
    firmware = Path("/usr/share/AAVMF/AAVMF_CODE.fd")
    if not firmware.exists():
        firmware = Path("/usr/share/qemu-efi-aarch64/QEMU_EFI.fd")
    variables = boot.parent / "vars.fd"
    template = Path("/usr/share/AAVMF/AAVMF_VARS.fd")
    if template.exists():
        shutil.copyfile(template, variables)
    else:
        with variables.open("wb") as f:
            f.truncate(64 * 1024 * 1024)
    return ["qemu-system-aarch64", "-M", "virt", "-cpu", "cortex-a72",
        "-drive", f"if=pflash,format=raw,readonly=on,file={firmware}",
        "-drive", f"if=pflash,format=raw,file={variables}",
        "-device", "qemu-xhci,id=usb",
        "-drive", f"if=none,id=stick,format=raw,file={boot}",
        "-device", "usb-storage,bus=usb.0,drive=stick", "-device", "ramfb", *common]


def collect(arch, image, tools, work):
    boot = work / "boot.img"
    output = work / "output.raw"
    log = work / "serial.log"
    nonce = secrets.token_hex(16)
    with output.open("wb") as f:
        f.write(nonce.encode())
        f.truncate(32 * 1024 * 1024)
    subprocess.run(["cp", "--reflink=auto", "--sparse=always", image, boot], check=True)
    (work / "job").write_text(JOB)
    (work / "runner").write_text(RUNNER.replace("@CACHE@", CACHE).replace("@NONCE@", nonce))
    feed.bfs_shell(tools, str(boot), [
        "mkdir -p myfs/system/settings/launch",
        f"cp :{work}/job myfs/system/settings/launch/airos-font-cache",
        f"cp :{work}/runner myfs/home/export-font-cache", "sync"])
    log.write_bytes(b"")
    with subprocess.Popen(emulator(arch, boot, output, log)) as guest:
        try:
            deadline = time.monotonic() + (150 if arch == "x86_64" else 600)
            with log.open("rb") as serial:
                tail = b""
                while time.monotonic() < deadline and guest.poll() is None:
                    tail = (tail + serial.read())[-65536:]
                    match = re.search(rb"FONT-CACHE-READY\s+(\d+) ([a-f0-9]{64})", tail)
                    if match:
                        size = int(match[1])
                        if not 20 < size <= MAX_SIZE:
                            raise ValueError("invalid font cache size")
                        with output.open("rb") as disk:
                            data = disk.read(size)
                        if hashlib.sha256(data).hexdigest().encode() != match[2]:
                            raise ValueError("incomplete font cache transfer")
                        return data
                    if b"PANIC:" in tail:
                        break
                    time.sleep(1)
            raise RuntimeError("no font cache from guest:\n" + tail[-1200:].decode(errors="replace"))
        finally:
            guest.terminate()
            try:
                guest.wait(10)
            except subprocess.TimeoutExpired:
                guest.kill()


def install(image, tools, work, data):
    (work / "cache").write_bytes(data)
    feed.bfs_shell(tools, str(image), [
        "mkdir -p myfs/system/cache",
        f"cp :{work}/cache myfs/{CACHE}", f"chmod 600 myfs/{CACHE}", "sync"])
    # bfs_shell can report individual command failures with exit status 0.
    feed.bfs_shell(tools, str(image), [f"cp myfs/{CACHE} :{work}/check"])
    if (work / "check").read_bytes() != data:
        raise RuntimeError("font cache readback failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("arch", choices=["x86_64", "arm64"])
    parser.add_argument("image", type=Path)
    parser.add_argument("tools", type=Path)
    parser.add_argument("--best-effort", action="store_true",
        help="allow the normal first-boot scan if the disposable boot fails")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="fonts-") as tmp:
        work = Path(tmp)
        try:
            data = collect(args.arch, args.image, args.tools, work)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, SystemExit) as e:
            if not args.best_effort:
                raise
            print(f"Warning: leaving font scan to first boot: {e}", file=sys.stderr)
            return
        # Once we start writing to the actual ISO, failures must stop publication.
        install(args.image, args.tools, work, data)
        print(f"Installed {len(data)} bytes of app_server font metadata")


if __name__ == "__main__":
    main()
