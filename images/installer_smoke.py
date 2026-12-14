"""Require the x86_64 installer boots even when a publisher is run by hand."""

from pathlib import Path
import re


def require_installer_smoke(directory):
    report = (Path(directory) / "smoke.log").read_text()
    if not report.startswith("SMOKE PASS: x86_64 airos-x86_64.iso.xz "):
        raise ValueError("No successful x86_64 image smoke test")

    # Match each guest result to its own boot. A PASS from an earlier
    # version of the smoke test did not cover BIOS USB or the Installer.
    required = {"bios-cd", "bios-usb", "uefi-usb", "uefi-nvme"}
    boot = None
    for line in report.splitlines()[1:]:
        if line and not line.startswith(" "):
            match = re.fullmatch(r"([\w-]+): PASS after \d+s", line)
            boot = match[1] if match else None
        elif line.strip() == "guest test installer_test.sh: PASS":
            required.discard(boot)
    if required:
        raise ValueError("Missing Installer check for " + ", ".join(sorted(required)))


if __name__ == "__main__":
    import sys
    require_installer_smoke(sys.argv[1])
