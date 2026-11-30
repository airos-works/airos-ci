#!/usr/bin/env bash
# Pinned Ubuntu amd64 tools for the RISC-V image, unpacked without root
# (sdk/riscv64-host.lock.json, checksums and all): the riscv64 Linux cross
# compiler, OpenSBI and SWIG that build the boot chain of the ClockworkPi
# R-01 (the Haiku tree's tools/riscv64/d1/build-u-boot.sh; the Haiku cross
# compiler cannot link firmware), OpenSSL's headers for U-Boot's host tools,
# and the U-Boot of QEMU's riscv64 "virt" machine, which the smoke test boots
# the image with.
#
#   $AIROS_TOOLCHAIN/riscv64-host/env.sh   CROSS_COMPILE, OPENSBI, HOSTCFLAGS,
#                                          HOSTLDFLAGS, QEMU_UBOOT, PATH (swig)
#   $AIROS_TOOLCHAIN/riscv64-host/key      the lock file's SHA-256
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"
[[ $(uname -m) == x86_64 ]] || die "the RISC-V host tools require Linux x86_64"
R=$AIROS_TOOLCHAIN/riscv64-host
LOCK=$AIROS_CI/sdk/riscv64-host.lock.json
mkdir -p "$R" "$AIROS_CACHE/riscv64-host"
exec 9>"$AIROS_LOCKS/riscv64-host.lock"
flock 9
key=$(sha256sum "$LOCK" | cut -d' ' -f1)
if [[ $(cat "$R/key" 2>/dev/null) != "$key" ]]; then
	rm -rf "$R/root" "$R/key"
	mkdir -p "$R/root"
	while IFS=$'\t' read -r url sha; do
		file=$AIROS_CACHE/riscv64-host/${url##*/}
		if [[ ! -f $file ]]; then
			curl -fLsS --retry 3 -o "$file.part" "$url"
			mv "$file.part" "$file"
		fi
		echo "$sha  $file" | sha256sum -c --quiet
		dpkg-deb -x "$file" "$R/root"
	done < <(python3 - "$LOCK" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1])):
    print(p['url'], p['sha256'], sep='\t')
PY
)
	echo "$key" > "$R/key"
fi
mkdir -p "$R/bin"
for tool in gcc cpp ld ar as objcopy objdump nm ranlib readelf strip size; do
	binary=$tool
	[[ $tool != gcc && $tool != cpp ]] || binary=$tool-15
	cat > "$R/bin/riscv64-linux-gnu-$tool" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH=$R/root/usr/lib/x86_64-linux-gnu\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}
exec $R/root/usr/bin/riscv64-linux-gnu-$binary "\$@"
EOF
	chmod +x "$R/bin/riscv64-linux-gnu-$tool"
done
# SWIG finds its library files through SWIG_LIB when it is not installed
swig_lib=$(ls -d "$R"/root/usr/share/swig/[0-9]* | head -n 1)
cat > "$R/bin/swig" <<EOF
#!/bin/sh
export SWIG_LIB=$swig_lib
exec $R/root/usr/bin/swig "\$@"
EOF
chmod +x "$R/bin/swig"
cat > "$R/env.sh" <<EOF
export PATH=$R/bin:\$PATH
export CROSS_COMPILE=$R/bin/riscv64-linux-gnu-
export OPENSBI=$R/root/usr/lib/riscv64-linux-gnu/opensbi/generic/fw_dynamic.bin
export HOSTCFLAGS="-I$R/root/usr/include -I$R/root/usr/include/x86_64-linux-gnu"
export HOSTLDFLAGS="-L$R/root/usr/lib/x86_64-linux-gnu -Wl,-rpath,$R/root/usr/lib/x86_64-linux-gnu"
export QEMU_UBOOT=$R/root/usr/lib/u-boot/qemu-riscv64_smode/u-boot.bin
EOF
. "$R/env.sh"
libgcc=$("${CROSS_COMPILE}gcc" -print-libgcc-file-name)
[[ -f $libgcc ]] || die "the cross compiler cannot find libgcc ($libgcc)"
[[ -f $OPENSBI ]] || die "no OpenSBI firmware ($OPENSBI)"
[[ -f $QEMU_UBOOT ]] || die "no U-Boot for QEMU ($QEMU_UBOOT)"
swig -version > /dev/null || die "swig does not run"
# U-Boot builds its Python libfdt against the host's Python headers
python3 -c 'import sysconfig, os, sys; sys.exit(not os.path.exists(os.path.join(sysconfig.get_paths()["include"], "Python.h")))' \
	|| die "install the Python headers (python3-dev; server/provision.sh)"
"${CROSS_COMPILE}gcc" --version | head -n 1
