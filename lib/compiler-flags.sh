#!/usr/bin/env bash
# compiler-flags.sh BUILD ARCH CROSS_DIR [PROFILE]
# Called under the architecture lock before Jam can reuse target objects.
# The SDK and the generic images share a directory. Compare the expanded flags,
# not the profile name or the generated UserBuildConfig (different on each run).
set -euo pipefail
rules=$(cd "$(dirname "$0")" && pwd)/compiler-flags.jam
cd "${1:?build directory}"
arch=${2:?architecture}
cross=${3:?cross tools directory}
profile=${4:-}
[[ -f build/BuildConfig && -f Jamfile ]]
probe=$(mktemp ./compiler-flags.XXXXXXXX)
trap 'rm -f "$probe"' EXIT
if ! jam -n -sJAMFILE="$rules" ${profile:+"@$profile"} airos-compiler-flags > "$probe"; then
	cat "$probe" >&2
	exit 1
fi
# Refuse to invalidate or bless the cache on a failed or incomplete probe.
if ! grep -q "^AIROS_FLAGS architecture $arch[[:space:]]*$" "$probe" \
		|| ! grep -q '^AIROS_FLAGS kernel_cxx .*freestanding' "$probe" \
		|| ! grep -q '^AIROS_FLAGS boot_optim -O' "$probe"; then
	echo "Incomplete Jam compiler settings for $arch" >&2
	cat "$probe" >&2
	exit 1
fi
flags=$(grep '^AIROS_FLAGS ' "$probe" | sed 's/^AIROS_FLAGS //; s/ *$//')
if grep -Eq ' -m(arch|cpu|tune)=native( |$)' <<< "$flags"; then
	echo 'Refusing a release tuned to the build host' >&2
	exit 1
fi
buildtools=$(cat "$cross/.buildtools-revision")
script=$(cat "$cross/.cross-tools-script")
# GCC's own target matters when Jam leaves -march or -mtune unspecified.
gcc=("$cross"/bin/*-haiku-gcc)
defaults=$(LC_ALL=C "${gcc[0]}" -Q --help=target |
	awk '$1 ~ /^-m(arch|cpu|tune|abi)=$/ && NF == 2 {print $1 $2}')
{
	printf 'buildtools %s\n' "$buildtools"
	printf 'cross_tools_script %s\n' "$script"
	printf 'gcc_defaults %s\n' "$(paste -sd' ' <<< "$defaults")"
	echo "$flags"
} > "$probe"
if ! cmp -s "$probe" compiler-flags; then
	if [[ -d objects/haiku ]]; then
		echo "Target compiler flags or toolchain changed, rebuilding $arch"
		rm -rf objects/haiku
	fi
	mv "$probe" compiler-flags
fi
cat compiler-flags
