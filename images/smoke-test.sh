#!/usr/bin/env bash
# smoke-test.sh TARGET [IMAGE_DIR]
#
# Boot a built image in QEMU (no hardware) and check that it reaches the
# desktop: the serial log must show input_server loading its add-ons (it
# starts with the graphical session, after app_server), no kernel debugger
# entry, and a screenshot after the guest tests must not be blank.
#   x86_64  qemu-system-x86_64 with KVM, booted four times: legacy BIOS with
#           the ISO as a CD (bios-cd) and an EHCI stick (bios-usb), then
#           UEFI firmware (OVMF) with the ISO
#           written to a USB stick, booting from its MBR's EFI system
#           partition as on a PC (uefi-usb), then the same from an NVMe drive
#           (uefi-nvme), as the X399 and most PCs start
#   arm64   qemu-system-aarch64 (virt, UEFI firmware), the ISO as a USB disk,
#           with an empty NVMe drive the boot device scan must get through
#           (the ROCK 5 starts from NVMe)
#   apple   as arm64, from a stick made of the image (a bare BFS partition
#           image) behind an EFI system partition with the published
#           airos-apple-loader.efi as EFI/BOOT/BOOTAA64.EFI, which is how a
#           Mac's U-Boot starts it. QEMU has no Apple machine: this shows the
#           image boots to the desktop and that the Apple drivers keep out of
#           the way elsewhere, nothing about a Mac.
#   riscv64 qemu-system-riscv64 (virt, one CPU and 1 GiB as the ClockworkPi
#           R-01 has; OpenSBI and U-Boot in S-mode as the UEFI firmware), the
#           SD image as a virtio disk, twice: on QEMU's generic CPU and on its
#           T-Head C906, the R-01's CPU, where the loader's check for
#           T-Head's memory attribute extension runs (QEMU's C906 does not
#           have the extension itself). QEMU has no Allwinner D1 machine, so
#           the R-01's boot chain is only checked to be in place: an
#           Allwinner SPL at 8 KiB ahead of the first partition. No guest
#           tests yet.
#   rpi4    not booted (QEMU's raspi4b cannot run Haiku's Pi loader). The one
#           SD image starts the Raspberry Pi 4 and the Pi 5 (and 400, 500,
#           CM4, CM5), so what each board needs is checked instead: the
#           partition table; the boot files (the Pi 4's start4.elf, both
#           SoCs' device trees, the BCM2712 D0 overlay); config.txt's [pi5]
#           settings, without which the Pi 5's loader and kernel have no RP1
#           (console, USB, Ethernet); the drivers of both boards in the haiku
#           package and their Wi-Fi and Bluetooth firmware in airos_payload
#           (images/image-package.py require)
# Debug kernel (2026-11-13): when build-image.sh left a haiku package built
# with the kernel's debug checks at level 2 in IMAGE_DIR/debug-kernel (the
# nightly x86_64 builds), the image is booted once more from NVMe with that
# package in place of its own (NAME-kdebug2): lock and interrupt-state
# assertions, and new kernel memory filled with 0xcc, where QEMU's memory
# starts out zero and hides reads of fields nobody set. It only covers what
# QEMU makes happen: the nvme_disk boot panic fixed in haiku 2bc5e42fb7 (an
# admin-queue interrupt during start-up) passes here at level 2 as well,
# because QEMU's NVMe controller sends no interrupt for those commands.
# Regression checks on every boot (2026-11-01):
#   guest tests  the Haiku tree's tools/airos/ci/guest-tests, which
#                build-image.sh published in IMAGE_DIR/guest-tests, are copied
#                into the image and run once at boot (images/guest-tests.py);
#                each must exit with 0, their output is in the serial log
#   USB ports    the UEFI boots give QEMU's xHCI 30 ports (USB 3 ports 1-15,
#                USB 2 ports 16-30) and put the keyboard and tablet on ports 25
#                and 27: both must enumerate. A root hub clamped to 16 ports
#                once hid the X399's Bluetooth radio on port 20. A full-speed
#                hub on port 26 carries a mouse, which the guest test
#                usb_hub_child_test must find.
# Writes smoke.log, serial.log and screen.png (the first boot) next to the
# image; further boots add serial-NAME.log and screen-NAME.png. Every boot
# must pass.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

TARGET=${1:?usage: smoke-test.sh x86_64|arm64|rpi4|cubie|riscv64|apple [image dir]}
# The build directory whose tools (bfs_shell, package) read the image: the
# Mac's image is built in the arm64 one.
BUILD_NAME=$TARGET
[[ $TARGET != apple ]] || BUILD_NAME=arm64
DIR=${2:-$AIROS_ARTIFACTS/images/$TARGET/latest}
# The workflow passes the eventual public directory. The dashboard runs
# without an argument immediately after build-image.sh.
publish=
if [[ $TARGET == x86_64 ]]; then
	pending=$AIROS_DATA/pending-images/$TARGET
	if [[ -z ${2:-} && -d $pending/current ]]; then
		DIR=$AIROS_ARTIFACTS/images/$TARGET/$(basename "$(readlink -f "$pending/current")")
	fi
	if [[ ${DIR%/*} == "$AIROS_ARTIFACTS/images/$TARGET" && -d $pending/${DIR##*/} ]]; then
		publish=$DIR
		DIR=$pending/${DIR##*/}
	fi
fi
DIR=$(readlink -f "$DIR")
[[ $TARGET != x86_64 ]] || rm -f "$DIR/smoke.log"
TIMEOUT=${SMOKE_TIMEOUT:-240}
# The image build's record (lib/status.py): the smoke test finishes it (the
# trap below).
BUILD_ID=${BUILD_ID:-$(python3 "$AIROS_CI/lib/status.py" current "$TARGET" 2>/dev/null || true)}
if [[ -n $BUILD_ID ]]; then
	if [[ -z ${BUILD_LOGGING:-} ]]; then
		exec > >(tee -a "$AIROS_DATA/builds/$BUILD_ID/log.txt") 2>&1
	fi
	build_stage "smoke test" "$TARGET in QEMU"
	python3 "$AIROS_CI/lib/status.py" set "$BUILD_ID" "smoke_pid=$$" || true
fi
work=
trap 'status=$?; kill $(jobs -p) 2>/dev/null || true; [[ -z $work ]] || rm -rf "$work"
	[[ -z $BUILD_ID ]] || python3 "$AIROS_CI/lib/status.py" end "$BUILD_ID" \
		$([[ $status == 0 ]] && echo done || echo failed) \
		"smoke=$([[ $status == 0 ]] && echo pass || echo fail)"' EXIT

images=("$DIR"/*.xz)
image=${images[0]}
# Allow for the raw image, package extraction and writable boot overlays.
# The nightly debug boot also needs a second raw image. On the build server
# the target's Jam tree and the shared temporary directory are on separate SSDs.
image_bytes=$(xz --robot --list "$image" | awk '$1 == "totals" {print $5}')
required=$((image_bytes + 1024 * 1024 * 1024))
[[ ! -f $DIR/debug-kernel/haiku.hpkg ]] || ((required += image_bytes))
if (( $(df -B1 --output=avail "$TMPDIR" | tail -1) < required )); then
	build_dir=$AIROS_BUILD/haiku-$BUILD_NAME
	(( $(df -B1 --output=avail "$build_dir" | tail -1) >= required )) \
		|| die "smoke test needs $required bytes in $TMPDIR or $build_dir"
	note "low space in $TMPDIR; using $build_dir for the smoke test"
	export TMPDIR=$build_dir
fi
work=$(mktemp -d "$TMPDIR/smoke-$TARGET-XXXXXX")

xz -dc "$image" > "$work/image"

# Every application image must carry airStore without the optional apps.
tools=$AIROS_BUILD/haiku-$BUILD_NAME/objects/linux/x86_64/release/tools
[[ $TARGET == riscv64 ]] || python3 "$AIROS_CI/images/image-package.py" store "$work/image" "$tools"

if [[ $TARGET == riscv64 ]]; then
	# The layout: the EFI system partition from 4 MiB, the BFS volume, the
	# StarFive SDK U-Boot's partition; the loader on the ESP; and the
	# ClockworkPi R-01's boot chain at 8 KiB, which starts with an Allwinner
	# SPL ("eGON.BT0" after its jump) and ends before the first partition.
	python3 - "$work/image" <<'PY_CHECK' > "$DIR/layout.log"
import json, subprocess, sys
path = sys.argv[1]
parts = json.loads(subprocess.check_output(['/sbin/sfdisk', '-J', path]))['partitiontable']['partitions']
assert len(parts) == 3, parts
assert parts[0]['start'] == 8192 and parts[0]['type'].lower() == 'ef', parts[0]
assert parts[1]['type'].lower() == 'eb', parts[1]
assert parts[2]['type'].lower() == 'c', parts[2]
with open(path, 'rb') as image:
    image.seek(8192 + 4)
    assert image.read(8) == b'eGON.BT0', 'no Allwinner SPL at 8 KiB'
    image.seek(8192 + 16)
    spl = int.from_bytes(image.read(4), 'little')
    assert 0 < spl < parts[0]['start'] * 512 - 8192, spl
    print(f'Allwinner SPL of {spl} bytes at 8 KiB; partitions:')
for part in parts:
    print(f"  {part['start']:>8} +{part['size']:<8} type {part['type']}")
PY_CHECK
	for required in EFI/BOOT/BOOTRISCV64.EFI uEnv.txt; do
		mdir -i "$work/image@@$((8192 * 512))" "::/$required" >> "$DIR/layout.log"
	done
	cat "$DIR/layout.log"
fi

if [[ $TARGET == cubie ]]; then
	# The board boot chain is outside the GPT partitions. Verify it and the
	# ESP before the UEFI boot below (QEMU does not emulate the A733 SoC).
	sgdisk -v "$work/image" > "$DIR/layout.log"
	grep -q 'No problems found' "$DIR/layout.log" || die "invalid Cubie GPT"
	python3 - "$work/image" <<'PY_CHECK'
import json, subprocess, sys
path = sys.argv[1]
parts = json.loads(subprocess.check_output(['sfdisk', '-J', path]))['partitiontable']['partitions']
assert len(parts) == 2 and parts[0]['start'] == 32768
assert parts[0]['type'].upper() == 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'
assert parts[1]['type'].upper() == '42465331-3BA3-10F1-802A-4861696B7521'
with open(path, 'rb') as image:
    for sector in [256, 2064, 24576]:
        image.seek(sector * 512)
        assert any(image.read(512)), f'boot chain missing at sector {sector}'
PY_CHECK
	for required in boot.scr airos/u-boot.bin EFI/BOOT/BOOTAA64.EFI dtb/allwinner/sun60i-a733-cubie-a7s.dtb; do
		mdir -i "$work/image@@16777216" "::/$required" >> "$DIR/layout.log"
	done
fi

if [[ $TARGET == rpi4 ]]; then
	offset=$(( $(/sbin/sfdisk -J "$work/image" | python3 -c 'import json,sys; print(json.load(sys.stdin)["partitiontable"]["partitions"][0]["start"])') * 512 ))
	{
		echo "partitions:"
		/sbin/sfdisk -l "$work/image"
		echo "boot partition files:"
		mdir -i "$work/image@@$offset" -/ -b ::/ | sort
	} | tee "$DIR/smoke.log"
	# Both boards: the loader and the boot archive. The Pi 4: its firmware
	# (start4.elf) and device tree. The Pi 5: no start*.elf (its EEPROM
	# bootloader reads config.txt), its device trees, and the overlay the
	# firmware applies to D0 steppings (without it the tree describes a C0).
	for required in config.txt cmdline.txt airos-boot.txt airos-loader.img airos-boot.tgz \
			start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2711-rpi-400.dtb \
			bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb bcm2712-d-rpi-5-b.dtb \
			bcm2712-rpi-500.dtb overlays/bcm2712d0.dtbo; do
		grep -q "^::/$required\$" "$DIR/smoke.log" || die "the boot partition has no $required"
	done
	# config.txt's [pi5] section: the firmware leaves the PCIe x4 link to the
	# RP1 up and its UART0 set up for the loader (haiku docs/rpi5/BOOT.md).
	mtype -i "$work/image@@$offset" ::/config.txt > "$work/config.txt"
	if ! python3 - "$work/config.txt" <<'PY_CONFIG' >> "$DIR/smoke.log" 2>&1; then
import sys
section, settings = "all", {}
for line in open(sys.argv[1]):
    line = line.split("#", 1)[0].strip()
    if line.startswith("[") and line.endswith("]"):
        section = line[1:-1]
    elif "=" in line:
        settings.setdefault(section, set()).add(line.replace(" ", ""))
need = {"all": ["arm_64bit=1", "kernel_address=0x80000"],
    "pi4": ["enable_gic=1"],
    "pi5": ["enable_rp1_uart=1", "pciex4_reset=0", "framebuffer_depth=32"]}
missing = [f"[{s}] {v}" for s, values in need.items() for v in values
    if v not in settings.get(s, set())]
if missing:
    sys.exit("config.txt lacks " + ", ".join(missing))
print("config.txt: [pi4] and [pi5] settings present")
PY_CONFIG
		tail -n 1 "$DIR/smoke.log"
		die "config.txt does not start both boards"
	fi
	tail -n 1 "$DIR/smoke.log"
	# The drivers of both boards (haiku) and the Wi-Fi and Bluetooth firmware
	# their CYW43455 needs (airos_payload), from the image itself.
	tools=$AIROS_BUILD/haiku-$BUILD_NAME/objects/linux/x86_64/release/tools
	[[ -x $tools/bfs_shell/bfs_shell ]] || die "no bfs_shell in $tools for the package checks"
	drivers=add-ons/kernel/drivers
	python3 "$AIROS_CI/images/image-package.py" require "$work/image" "$tools" haiku \
		add-ons/kernel/busses/usb/xhci add-ons/kernel/busses/pci/bcm2711 \
		add-ons/kernel/busses/mmc/bcm2711_emmc2 add-ons/kernel/generic/rpi_firmware \
		add-ons/accelerants/rpi_display.accelerant \
		$drivers/graphics/rpi_display $drivers/graphics/v3d \
		$drivers/network/bcm_genet $drivers/network/rp1_gem \
		$drivers/bin/broadcomfmac $drivers/bin/h4bcm $drivers/bin/rpi_hevc \
		$drivers/bin/bcm2835_audio $drivers/bin/bcm2712_hdmi_audio \
		$drivers/bin/rpi_thermal $drivers/bin/vchiq >> "$DIR/smoke.log" 2>&1 \
		|| { tail -n 3 "$DIR/smoke.log"; die "the haiku package lacks Pi drivers"; }
	tail -n 1 "$DIR/smoke.log"
	firmware=data/airos/non-packaged/data/firmware
	python3 "$AIROS_CI/images/image-package.py" require "$work/image" "$tools" airos_payload \
		$firmware/broadcomfmac/brcmfmac43455-sdio.bin \
		$firmware/broadcomfmac/brcmfmac43455-sdio.clm_blob \
		$firmware/broadcomfmac/brcmfmac43455-sdio.txt \
		$firmware/h4bcm/BCM4345C0.hcd >> "$DIR/smoke.log" 2>&1 \
		|| { tail -n 3 "$DIR/smoke.log"; die "airos_payload lacks the Pi's Wi-Fi or Bluetooth firmware"; }
	tail -n 1 "$DIR/smoke.log"
	echo "SMOKE PASS: SD image has the boot files, drivers and firmware of the Pi 4 and Pi 5" \
		| tee -a "$DIR/smoke.log"
	exit 0
fi

# The regression tests published with the image go into this copy of it and
# run once at boot (images/guest-tests.py); bfs_shell is the image build's.
guest_tests=
if [[ $TARGET == x86_64 ]]; then
	# Fail even if no guest programs were collected by the image build.
	[[ -d $DIR/guest-tests && -n $(ls -A "$DIR/guest-tests") ]] || die "no x86_64 guest tests"
	python3 "$AIROS_CI/images/image-package.py" require "$work/image" "$tools" airos_payload \
		data/airos/non-packaged/add-ons/kernel/drivers/bin/nvidia_rm \
		data/airos/non-packaged/add-ons/kernel/drivers/bin/nvidia_rm_modeset \
		data/airos/non-packaged/add-ons/kernel/drivers/bin/nvidia_rm_core
	cp -r "$DIR/guest-tests" "$work/guest-tests"
	cp "$AIROS_CI/images/installer_test.sh" "$work/guest-tests/"
	guest_tests=$work/guest-tests
elif [[ -d $DIR/guest-tests && -n $(ls -A "$DIR/guest-tests") ]]; then
	guest_tests=$DIR/guest-tests
fi
if [[ -n $guest_tests ]]; then
	tools=$AIROS_BUILD/haiku-$BUILD_NAME/objects/linux/x86_64/release/tools
	[[ -x $tools/bfs_shell/bfs_shell ]] || die "no bfs_shell in $tools for the guest tests"
	python3 "$AIROS_CI/images/guest-tests.py" inject "$work/image" "$tools" "$guest_tests"
fi

# The debug kernel's copy of the image (with the guest tests too): its haiku
# package replaced by the level-2 build of the same tree
# (images/image-package.py checks that its kernel is level 2).
kdebug=
if [[ -f $DIR/debug-kernel/haiku.hpkg ]]; then
	tools=$AIROS_BUILD/haiku-$BUILD_NAME/objects/linux/x86_64/release/tools
	cp --sparse=always "$work/image" "$work/image-kdebug2"
	python3 "$AIROS_CI/images/image-package.py" replace "$work/image-kdebug2" "$tools" \
		"$DIR/debug-kernel/haiku.hpkg" --kernel-debug-level 2
	kdebug=1
fi

# The Mac's image: a stick with an EFI system partition (64 MiB, the loader)
# ahead of the BFS partition (the image, guest tests and all), GPT.
if [[ $TARGET == apple ]]; then
	loader=$DIR/airos-apple-loader.efi
	[[ -f $loader ]] || die "no airos-apple-loader.efi in $DIR"
	bfs_bytes=$(stat -c %s "$work/image")
	(( bfs_bytes % 512 == 0 )) || die "the image is no whole number of sectors"
	rm -f "$work/esp.img"
	truncate -s 64M "$work/esp.img"
	mkfs.vfat -F 32 -n AIROSEFI "$work/esp.img" > /dev/null
	mmd -i "$work/esp.img" ::/EFI ::/EFI/BOOT
	mcopy -i "$work/esp.img" "$loader" ::/EFI/BOOT/BOOTAA64.EFI
	truncate -s $(( (1 + 64 + 1) * 1048576 + bfs_bytes )) "$work/stick"
	/sbin/sfdisk -q "$work/stick" <<-SFDISK
		label: gpt
		start=2048, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI"
		start=133120, size=$(( bfs_bytes / 512 )), type=42465331-3BA3-10F1-802A-4861696B7521, name="airOS"
	SFDISK
	dd if="$work/esp.img" of="$work/stick" bs=1M seek=1 conv=notrunc,sparse status=none
	dd if="$work/image" of="$work/stick" bs=1M seek=65 conv=notrunc,sparse status=none
	mv "$work/stick" "$work/image"
	rm -f "$work/esp.img"
fi

# overlay NAME BASE: a copy-on-write disk ($work/NAME.qcow2) of the image BASE,
# as a PC's firmware sees a stick or drive the ISO was written to: it boots
# from the EFI system partition in the MBR. OVMF would take the ISO's El
# Torito EFI image instead, so the overlay's El Torito boot record (sector 17)
# has its identifier spoilt, which OVMF then ignores.
overlay() {
	local name=$1 base=$2
	rm -f "$work/$name.qcow2"
	qemu-img create -q -f qcow2 -b "$base" -F raw "$work/$name.qcow2"
	if [[ $(head -c 34846 "$base" | tail -c 23) == "EL TORITO SPECIFICATION" ]]; then
		qemu-io -f qcow2 -c "write -P 0x58 34823 1" "$work/$name.qcow2" >/dev/null
	fi
}

# The UEFI boots' xHCI: 15 USB 3 ports (1-15) and 15 USB 2 ports (16-30), more
# than the 16 a SuperSpeed hub descriptor allows an external hub. The stick is
# a USB 3 device on port 1; the full-speed keyboard and tablet sit on USB 2
# ports 25 and 27 (QEMU port=10 and 12), which Haiku logs 0-based as "port 24"
# and "port 26" of the root hub. A full-speed QEMU usb-hub sits on port 26
# ("port 25") with a mouse on its first port: the guest test
# usb_hub_child_test checks that the mouse enumerates (devices behind a
# full-speed hub got a wrong route string from xHCI).
xhci=(-device qemu-xhci,id=xhci,p2=15,p3=15
	-device usb-kbd,bus=xhci.0,port=10 -device usb-tablet,bus=xhci.0,port=12
	-device usb-hub,bus=xhci.0,port=11 -device usb-mouse,bus=xhci.0,port=11.1)
xhci_stick=bus=xhci.0,port=1

# qemu_for BOOT: the QEMU command line of one way to boot the image, in qemu,
# the root hub ports (Haiku's numbering) whose devices must enumerate, in
# usb_ports, and the serial log lines the boot must have, in must_log
# ("<extended regex>|<what failed>"). BOOT-kdebug2 boots the debug kernel's
# copy of the image the same way.
qemu_for() {
	usb_ports=()
	must_log=()
	local image=$work/image
	[[ $1 != *-kdebug2 ]] || image=$work/image-kdebug2
	# The NVMe drive's controller must come up: its driver starts during the
	# boot device scan, before the boot volume is mounted, where a panic
	# leaves a machine that cannot start at all.
	local nvme_attached='nvme_disk: attached to NVMe device|the NVMe drive was not found'
	case $TARGET/${1%-kdebug2} in
		x86_64/bios-cd)
			qemu=(qemu-system-x86_64 -enable-kvm -cpu host -m 4096 -smp 4
				-cdrom "$image" -boot d -vga std) ;;
		x86_64/bios-usb)
			# Legacy installation media on an Ivy Bridge PC (haiku#344).
			# Use a writable snapshot and SeaBIOS's USB 2 boot path.
			qemu=(qemu-system-x86_64 -enable-kvm -cpu IvyBridge -m 8066 -smp 4
				-device ich9-usb-ehci1,id=ehci
				-drive if=none,id=stick,format=raw,snapshot=on,file="$image"
				-device usb-storage,bus=ehci.0,drive=stick,removable=on,bootindex=1
				-vga std)
			must_log=('Mounted boot partition: /dev/disk/usb/|the stick was not mounted') ;;
		x86_64/uefi-nvme)
			# The drive is the only disk, so OVMF boots it by itself. Four
			# CPUs: the driver gives each its I/O queue and interrupt.
			overlay nvme "$image"
			cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
			qemu=(qemu-system-x86_64 -enable-kvm -cpu host -m 4096 -smp 4
				-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
				-drive if=pflash,format=raw,file="$work/vars.fd"
				"${xhci[@]}"
				-drive if=none,id=nvme,format=qcow2,file="$work/nvme.qcow2"
				-device nvme,serial=airos-smoke,drive=nvme
				-vga std)
			usb_ports=(24 25 26)
			must_log=("$nvme_attached") ;;
		x86_64/uefi-usb)
			overlay stick "$image"
			# The stick is the only disk, so OVMF boots it by itself.
			cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
			qemu=(qemu-system-x86_64 -enable-kvm -cpu host -m 4096 -smp 4
				-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
				-drive if=pflash,format=raw,file="$work/vars.fd"
				"${xhci[@]}"
				-drive if=none,id=stick,format=qcow2,file="$work/stick.qcow2"
				-device usb-storage,$xhci_stick,drive=stick,removable=on
				-vga std)
			usb_ports=(24 25 26) ;;
		arm64/uefi-usb|cubie/uefi-usb|apple/uefi-usb)
			fw=/usr/share/AAVMF/AAVMF_CODE.fd
			[[ -f $fw ]] || fw=/usr/share/qemu-efi-aarch64/QEMU_EFI.fd
			cp /usr/share/AAVMF/AAVMF_VARS.fd "$work/vars.fd" 2>/dev/null || truncate -s 64M "$work/vars.fd"
			# An empty NVMe drive beside the stick (the firmware still
			# boots the stick, the only disk with a system).
			rm -f "$work/nvme-empty.raw"
			truncate -s 64M "$work/nvme-empty.raw"
			qemu=(qemu-system-aarch64 -M virt -cpu cortex-a72 -m 4096 -smp 4
				-drive if=pflash,format=raw,readonly=on,file="$fw"
				-drive if=pflash,format=raw,file="$work/vars.fd"
				"${xhci[@]}"
				-drive if=none,id=stick,format=raw,file="$image"
				-device usb-storage,$xhci_stick,drive=stick
				-drive if=none,id=nvme,format=raw,file="$work/nvme-empty.raw"
				-device nvme,serial=airos-smoke,drive=nvme
				-device ramfb)
			usb_ports=(24 25 26)
			must_log=("$nvme_attached") ;;
		riscv64/uefi-virtio|riscv64/uefi-virtio-c906)
			# OpenSBI is QEMU's own; U-Boot (S-mode) the pinned Ubuntu
			# build (sdk/build-riscv64-host.sh). The image is opened as a
			# snapshot. The keyboard and tablet sit on the xHCI's ports 1
			# and 2 as QEMU assigns them.
			. "$AIROS_TOOLCHAIN/riscv64-host/env.sh"
			local cpu=rv64
			[[ $1 != *-c906 ]] || cpu=thead-c906
			qemu=(qemu-system-riscv64 -M virt -cpu $cpu -m 1024 -smp 1
				-bios default -kernel "$QEMU_UBOOT"
				-drive if=none,id=disk,format=raw,snapshot=on,file="$image"
				-device virtio-blk-device,drive=disk
				-device virtio-gpu-device
				-device qemu-xhci -device usb-kbd -device usb-tablet
				-netdev user,id=net -device virtio-net-device,netdev=net)
			# The loader says which CPU it found.
			[[ $1 != *-c906 ]] \
				|| must_log=('T-Head C9xx CPU|the loader did not recognise the T-Head C906') ;;
		*) die "no QEMU set-up for $TARGET/$1" ;;
	esac
}

# boot BOOT SUFFIX: boot the image one way and check that it reaches the
# desktop. Copies its serial log and screenshot next to the image as
# serialSUFFIX.log and screenSUFFIX.png, sets result (PASS or FAIL) and appends
# a report to $work/report.
boot() {
	local name=$1 suffix=$2
	local serial=$work/$name.serial monitor=$work/$name.sock screen=$work/$name.png
	note "boot $name"
	rm -f "$DIR/serial$suffix.log" "$DIR/screen$suffix.png" "$DIR/screen$suffix.ppm"
	: > "$serial"
	qemu_for "$name"
	"${qemu[@]}" -display none -serial "file:$serial" -monitor "unix:$monitor,server,nowait" \
		-no-reboot &
	local qemu_pid=$! i
	result=FAIL
	for ((i = 0; i < TIMEOUT; i += 5)); do
		sleep 5
		kill -0 $qemu_pid 2>/dev/null || break
		if grep -aqE "Welcome to Kernel Debugging Land|PANIC:" "$serial"; then
			break
		fi
		if grep -aq "AddOnManager::" "$serial"; then
			result=PASS
			# On x86 the guest itself waits for the Installer window.
			[[ $TARGET == x86_64 ]] || sleep 30
			break
		fi
	done
	# An emulated arm64 boot can take over two minutes to run the suite.
	# Allow two minutes without a new test starting, five minutes total.
	# The guest's one-minute limit on each test still applies.
	local waited started=0 count deadline=120
	for ((waited = 0; waited < deadline && waited < 300; waited += 5)); do
		[[ -n $guest_tests && $result == PASS ]] || break
		kill -0 $qemu_pid 2>/dev/null || break
		if grep -aqE "Welcome to Kernel Debugging Land|PANIC:" "$serial"; then
			result=FAIL
			break
		fi
		grep -aq "GUEST TESTS DONE" "$serial" && break
		count=$(grep -acE 'GUEST TEST [^: ]+: start' "$serial" || true)
		if (( count > started )); then
			started=$count
			deadline=$((waited + 120))
		fi
		sleep 5
	done
	if kill -0 $qemu_pid 2>/dev/null; then
		# Sample the running CPU before stopping a timed-out C906 boot.
		# The last serial line alone did not locate the stall in haiku#698.
		if [[ $name == uefi-virtio-c906 ]] && (( i >= TIMEOUT )); then
			local sample
			for sample in 1 2 3; do
				(( sample == 1 )) || sleep 1
				echo "$name: timeout, register sample $sample" >> "$work/report"
				# Drop the monitor banner, echoed command and final prompt.
				printf 'info registers\n' | timeout 3 socat - "UNIX-CONNECT:$monitor" \
					| sed -e '/^QEMU /d' -e '/^(qemu)/d' -e 's/\r$//' >> "$work/report" \
					|| echo "could not read QEMU registers" >> "$work/report"
			done
		fi
		printf 'screendump %s\n' "$work/$name.ppm" | socat - "UNIX-CONNECT:$monitor" >/dev/null 2>&1 || true
		sleep 2
		python3 -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])' \
			"$work/$name.ppm" "$screen" 2>/dev/null || cp "$work/$name.ppm" "$DIR/screen$suffix.ppm" 2>/dev/null || true
		printf 'quit\n' | socat - "UNIX-CONNECT:$monitor" >/dev/null 2>&1 || kill $qemu_pid
	fi
	wait $qemu_pid 2>/dev/null || true
	cp "$serial" "$DIR/serial$suffix.log"
	[[ ! -f $screen ]] || cp "$screen" "$DIR/screen$suffix.png"
	local details colours port
	details=$(grep -aE "Welcome to Kernel Debugging Land|PANIC:|AddOnManager::" "$serial" | head -5 || true)
	for port in "${usb_ports[@]}"; do
		if ! grep -aqE "usb hub [0-9]+: port $port: new device connected" "$serial"; then
			result=FAIL
			details+=$'\n'"the USB device on xHCI port $((port + 1)) did not enumerate"
		fi
	done
	local check
	for check in "${must_log[@]}"; do
		if ! grep -aqE "${check%|*}" "$serial"; then
			result=FAIL
			details+=$'\n'"${check##*|}"
		fi
	done
	if [[ -n $guest_tests ]]; then
		local tests_report
		if tests_report=$(python3 "$AIROS_CI/images/guest-tests.py" check "$serial" "$guest_tests"); then
			details+=$'\n'"$tests_report"
		else
			result=FAIL
			details+=$'\n'"$tests_report"
		fi
	fi
	# Check again after the settle time and guest tests. A panic can leave
	# a perfectly colourful screenshot and AddOnManager in the log.
	if grep -aqE "Welcome to Kernel Debugging Land|PANIC:" "$serial"; then
		result=FAIL
		details+=$'\n'"kernel debugger or panic during boot"
	fi
	if [[ $TARGET == x86_64 ]]; then
		# QEMU has no NVIDIA card. Require a real probe with user add-ons
		# enabled and reject the old unconditional RM startup (haiku#344).
		if ! grep -aqF 'nvidia_rm: no supported PCI display controller' "$serial" \
			|| grep -aqE 'nvidia_rm: module_init|nvidia-modeset: Loading' "$serial"; then
			result=FAIL
			details+=$'\n'"missing NVIDIA PCI check or RM started without a GPU"
		fi
		if ! grep -aqF 'GUEST TESTS DONE' "$serial"; then
			result=FAIL
			details+=$'\n'"the guest suite did not finish"
		fi
		if [[ ! -f $screen ]]; then
			result=FAIL
			details+=$'\n'"missing screenshot"
		fi
	fi
	if [[ $result == PASS && -f $screen ]]; then
		# A drawn desktop has hundreds of colours; a blank or hung screen a few.
		colours=$(python3 -c 'import sys; from PIL import Image; print(len(Image.open(sys.argv[1]).getcolors(1 << 20) or []))' "$screen")
		details+=$'\n'"screenshot: $colours colours"
		(( colours > 64 )) || { result=FAIL; details+=" (the screen is blank)"; }
	fi
	{
		echo "$name: $result after ${i}s"
		[[ -z $details ]] || sed 's/^/  /' <<< "$details"
	} | tee -a "$work/report"
	summary+=("$name $result after ${i}s")
}

case $TARGET in
	x86_64) boots=(bios-cd bios-usb uefi-usb uefi-nvme) ;;
	arm64|cubie|apple) boots=(uefi-usb) ;;
	riscv64)
		"$AIROS_CI/sdk/build-riscv64-host.sh" > /dev/null
		boots=(uefi-virtio uefi-virtio-c906)
		# QEMU emulates the CPU: the boot takes about twice an arm64 one
		TIMEOUT=${SMOKE_TIMEOUT:-420} ;;
	*) die "unknown target $TARGET" ;;
esac
# The debug kernel starts the way the machines it is for start: from NVMe on
# PCs, from the stick (beside an NVMe drive) on arm64 (build-image.sh builds
# it for x86_64 only so far).
if [[ -n $kdebug ]]; then
	case $TARGET in
		x86_64) boots+=(uefi-nvme-kdebug2) ;;
		*) boots+=(uefi-usb-kdebug2) ;;
	esac
fi
overall=PASS
summary=()
: > "$work/report"
for n in "${!boots[@]}"; do
	# The first boot's files keep the names the dashboard shows.
	suffix=-${boots[n]}
	(( n > 0 )) || suffix=
	boot "${boots[n]}" "$suffix"
	[[ $result == PASS ]] || overall=FAIL
done
# A nightly whose debug kernel did not build says so (build-image.sh goes on
# without it).
if [[ -f $DIR/debug-kernel/build-failed.txt ]]; then
	echo "debug kernel: its build failed, so it was not booted (debug-kernel/build-failed.txt)" \
		| tee -a "$work/report"
fi
printf -v summary_text '%s, ' "${summary[@]}"
{
	echo "SMOKE $overall: $TARGET $(basename "$image") (${summary_text%, })"
	cat "$work/report"
} > "$DIR/smoke.log"
head -n 1 "$DIR/smoke.log"
[[ $overall == PASS ]]
if [[ -n $guest_tests ]]; then
	python3 "$AIROS_CI/images/airbench.py" collect "$DIR" "$AIROS_ARTIFACTS/images/$TARGET" "${boots[@]}" \
		|| echo "warning: airBench report unavailable" >&2
fi
if [[ -n $publish ]]; then
	python3 "$AIROS_CI/images/installer_smoke.py" "$DIR"
	# Only verified images become visible to nginx and the dashboard.
	mv -T "$DIR" "$publish"
	ln -sfn "${publish##*/}" "${publish%/*}/latest"
	ls -1dt "${publish%/*}"/2* | tail -n +6 | xargs -r rm -rf
fi
