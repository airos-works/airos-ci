#!/usr/bin/env python3
"""summit/check-hardening.py STAGE SYSROOT FORTIFY [--skip DIR]...

Checks the ELF files of a Summit package's staging tree for the hardening of
summit/hardening.sh (summit#458), so that a build that loses a flag fails
instead of shipping without it:

- every ELF built here: a shared object or position-independent executable
  (Haiku links programs so), PT_GNU_RELRO, DT_BIND_NOW (DF_BIND_NOW or
  DF_1_NOW) and a PT_GNU_STACK that is not executable;
- Summit's own programs and libraries (the engine, the browser,
  libWebKitLegacy): __stack_chk_fail imported, and with FORTIFY > 0
  libWebKit and the browser at least one other __*_chk function
  (_FORTIFY_SOURCE);
- every ELF: each __*_chk function it imports is one the SDK's libroot has,
  so a build for stock Haiku (no checking functions) never ships one that
  could not load.

--skip DIR (relative to STAGE) leaves out what is not built here (the private
Mesa, a release's compatibility libraries). READELF names readelf (default
"readelf"; GNU readelf reads every architecture's headers). Takes seconds.
"""
import argparse
import fnmatch
import os
import re
import subprocess
import sys

# Summit's own binaries: these must also have the stack protector, and the
# large ones FORTIFY's checked calls (in a small one the compiler may prove
# every call safe and make none).
OWN = ["libWebKit.so*", "libJavaScriptCore.so*", "WebProcess", "NetworkProcess", "GPUProcess", "WebKitWebDriver",
       "Summit", "libWebKitLegacy.so*"]
FORTIFIED = ["libWebKit.so*", "Summit"]
READELF = os.environ.get("READELF", "readelf")


def readelf(*args):
    return subprocess.run([READELF, "-W", *args], check=True, capture_output=True, text=True).stdout


def is_elf(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


def symbols(path, defined):
    """Dynamic symbols of PATH: the defined ones, or the undefined (imported) ones."""
    names = set()
    for line in readelf("--dyn-syms", path).splitlines():
        fields = line.split()
        # Num: Value Size Type Bind Vis Ndx Name
        if len(fields) < 8 or not fields[0].endswith(":"):
            continue
        name = fields[7].split("@")[0]
        if (fields[6] != "UND") == defined:
            names.add(name)
    return names


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("stage")
    parser.add_argument("sysroot")
    parser.add_argument("fortify", type=int)
    parser.add_argument("--skip", action="append", default=[])
    args = parser.parse_args()

    libroot = os.path.join(args.sysroot, "boot/system/lib/libroot.so")
    checking = {name for name in symbols(libroot, True) if re.fullmatch(r"__\w+_chk", name)}
    skip = [os.path.normpath(os.path.join(args.stage, d)) for d in args.skip]
    problems, checked, own = [], 0, 0
    for root, dirs, files in os.walk(args.stage):
        dirs[:] = [d for d in dirs if os.path.normpath(os.path.join(root, d)) not in skip]
        for name in sorted(files):
            path = os.path.join(root, name)
            if os.path.islink(path) or not is_elf(path):
                continue
            checked += 1
            rel = os.path.relpath(path, args.stage)
            header = readelf("-h", path)
            segments = readelf("-l", path)
            dynamic = readelf("-d", path)
            imports = symbols(path, False)
            lacks = []
            if not re.search(r"Type:\s+DYN", header):
                lacks.append("not position-independent")
            if "GNU_RELRO" not in segments:
                lacks.append("no RELRO")
            if not re.search(r"\(BIND_NOW\)|\(FLAGS\).*\bBIND_NOW\b|\(FLAGS_1\).*\bNOW\b", dynamic):
                lacks.append("no BIND_NOW")
            stack = re.search(r"GNU_STACK(?:\s+\S+){5}\s+(\S+)", segments)
            if not stack:
                lacks.append("no GNU_STACK (executable stack)")
            elif "E" in stack.group(1):
                lacks.append("executable stack")
            if any(fnmatch.fnmatch(name, pattern) for pattern in OWN):
                own += 1
                if "__stack_chk_fail" not in imports:
                    lacks.append("no stack protector")
                if args.fortify > 0 and any(fnmatch.fnmatch(name, p) for p in FORTIFIED) \
                        and not any(re.fullmatch(r"__\w+_chk", s) and s != "__stack_chk_fail" for s in imports):
                    lacks.append("no FORTIFY")
            missing = sorted(s for s in imports if re.fullmatch(r"__\w+_chk", s) and s not in checking)
            if missing:
                lacks.append("imports %s, which the SDK's libroot lacks" % ", ".join(missing))
            if lacks:
                problems.append("%s: %s" % (rel, "; ".join(lacks)))
    for line in problems:
        print("hardening: " + line, file=sys.stderr)
    if problems:
        print("hardening: %d of %d ELF files lack summit/hardening.sh's flags (summit#458)"
              % (len(problems), checked), file=sys.stderr)
        return 1
    print("hardening: %d ELF files (%d of Summit's own) have RELRO, BIND_NOW and a non-executable stack%s"
          % (checked, own, ", Summit's own the stack protector" + (" (and FORTIFY)" if args.fortify > 0 else "")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
