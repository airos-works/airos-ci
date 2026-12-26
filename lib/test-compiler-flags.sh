#!/usr/bin/env bash
# Exercise the cache with Jam and a small configured tree, without a full SDK.
set -euo pipefail
check=$(cd "$(dirname "$0")" && pwd)/compiler-flags.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir -p build cross/bin objects/haiku objects/linux
touch build/BuildConfig objects/haiku/stale objects/linux/host-tool
echo first > cross/.buildtools-revision
echo script > cross/.cross-tools-script
ln -s "$(command -v gcc)" cross/bin/x86_64-unknown-haiku-gcc
cat > Jamfile <<'JAM'
HAIKU_PACKAGING_ARCH = x86_64 ;
TARGET_KERNEL_C++FLAGS = -ffreestanding -fno-tree-vectorize ;
HAIKU_BOOT_OPTIM = -Os ;
OPTIM = -O2 ;
include UserBuildConfig ;
JAM
touch UserBuildConfig
probe() { "$check" "$work" x86_64 "$work/cross" > result ; }
probe
[[ ! -e objects/haiku && -e objects/linux/host-tool ]]
mkdir objects/haiku
touch objects/haiku/current
echo '# image contents changed' > UserBuildConfig
probe
[[ -f objects/haiku/current ]]
echo 'TARGET_CCFLAGS_x86_64 = -march=native ;' > UserBuildConfig
if probe 2>/dev/null; then exit 1; fi
[[ -f objects/haiku/current ]]
echo 'TARGET_KERNEL_C++FLAGS += -mbmi ;' > UserBuildConfig
probe
[[ ! -e objects/haiku ]]
grep -q '^kernel_cxx .* -mbmi$' compiler-flags
mkdir objects/haiku
echo second > cross/.buildtools-revision
probe
[[ ! -e objects/haiku && -e objects/linux/host-tool ]]
