# airos-ci common environment; source it from every script:
#   . "$(dirname "$0")/../lib/env.sh"
#
# Layout on the build server (airos-build). Everything can be overridden from
# the environment, so the scripts also run elsewhere.

AIROS_CI=${AIROS_CI:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
AIROS_ROOT=${AIROS_ROOT:-/data1/airos}        # sources, build trees, SDKs
AIROS_DATA=${AIROS_DATA:-/data2/airos}        # package pool, images, caches, logs

AIROS_SRC=${AIROS_SRC:-$AIROS_ROOT/src}           # git clones (fetch-only) and worktrees
AIROS_BUILD=${AIROS_BUILD:-$AIROS_ROOT/build}     # Haiku generated/ build directories
AIROS_SDK=${AIROS_SDK:-$AIROS_ROOT/sdk}           # <arch>/{env.sh,sysroot}: cross SDKs
AIROS_TOOLCHAIN=${AIROS_TOOLCHAIN:-$AIROS_ROOT/toolchain}  # jam and other host tools
AIROS_PACKAGES=${AIROS_PACKAGES:-$AIROS_DATA/packages}     # <arch>/*.hpkg: the air/OS package pool
AIROS_ARTIFACTS=${AIROS_ARTIFACTS:-$AIROS_DATA/artifacts}  # images, published over HTTP
AIROS_CACHE=${AIROS_CACHE:-$AIROS_DATA/cache}              # downloads, ccache
AIROS_LOCKS=${AIROS_LOCKS:-$AIROS_DATA/locks}
AIROS_WORK=${AIROS_WORK:-$AIROS_DATA/work}                 # per-job scratch space
# Symbol tables and debug information of stripped packages (apps/store-symbols.py):
# on /data4 once server/setup-data4.sh made it; AIROS_SYMBOLS= keeps none.
if [[ -d /data4/airos/symbols ]]; then
	AIROS_SYMBOLS=${AIROS_SYMBOLS-/data4/airos/symbols}
else
	AIROS_SYMBOLS=${AIROS_SYMBOLS-$AIROS_ARTIFACTS/symbols}
fi

GITHUB_OWNER=${GITHUB_OWNER:-airos-works}
HAIKU_REPO=${HAIKU_REPO:-https://github.com/$GITHUB_OWNER/haiku.git}
BUILDTOOLS_REPO=${BUILDTOOLS_REPO:-https://github.com/$GITHUB_OWNER/buildtools.git}

JOBS=${JOBS:-$(nproc)}
export PATH="$AIROS_TOOLCHAIN/bin:$PATH"
export TMPDIR=${TMPDIR_OVERRIDE:-$AIROS_DATA/tmp}
mkdir -p "$TMPDIR" "$AIROS_LOCKS" 2>/dev/null || true

die() { echo "error: $*" >&2; exit 1; }
note() { printf '\n== %s\n' "$*"; }

# with_lock NAME COMMAND...: run COMMAND holding an exclusive lock, so two jobs
# never write the same build tree (runners for different repos share the host).
with_lock() {
	local name=$1
	shift
	flock "$AIROS_LOCKS/$name.lock" "$@"
}

# prune_attributes BUILD: once a day, remove the entries of a Haiku build
# directory's attribute store (BUILD/attributes/<the file's user.haiku.id>)
# that no file under AIROS_ROOT or AIROS_DATA refers to; the build's attribute
# emulation never removes them, and every build remakes ~13 000 files. On
# 2026-10-28 x86_64's store reached ext4's limit for one directory (about
# 10 million entries, "index full" in the kernel log): "Failed to create
# attribute ... Unknown error -1". Takes a few minutes; call it under the
# build directory's lock.
prune_attributes() {
	local stamp=$1/attributes.pruned
	[[ -d $1/attributes ]] || return 0
	[[ ! -e $stamp || -n $(find "$stamp" -mmin +1440) ]] || return 0
	note "pruning $1/attributes"
	if python3 "$AIROS_CI/images/prune-attributes.py" "$1/attributes" "$AIROS_ROOT" "$AIROS_DATA"; then
		touch "$stamp"
	else
		echo "warning: $1/attributes was not pruned"
	fi
}

# haiku_arch_triplet ARCH
haiku_triplet() {
	case $1 in
		x86_64) echo x86_64-unknown-haiku ;;
		arm64) echo aarch64-unknown-haiku ;;
		riscv64) echo riscv64-unknown-haiku ;;
		*) die "unknown architecture $1" ;;
	esac
}

# What a build is for, AIROS_TARGET: "airos" (the default) builds for air/OS
# against the SDK of sdk/build-sdk.sh; a Haiku release ("r1beta6") builds for
# a stock installation of that release (and later Haiku) against the SDK of
# sdk/build-release-sdk.sh. Its packages never go into the air/OS pool.
# Haiku has no arm64 release: arm64's "r1beta6" is a pinned nightly of
# Haiku's master, whose packages are versioned r1~beta6_hrevN as well.
# sdk_name ARCH: the name of that SDK under $AIROS_SDK (x86_64, x86_64-r1beta6,
# arm64-r1beta6), which also names the target's build trees.
sdk_name() {
	case ${AIROS_TARGET:-airos} in
		airos) echo "$1" ;;
		r1beta6) [[ $1 == x86_64 || $1 == arm64 ]] || die "no Haiku ${AIROS_TARGET} SDK for $1"
			echo "$1-$AIROS_TARGET" ;;
		*) die "unknown AIROS_TARGET ${AIROS_TARGET} (airos or a Haiku release: r1beta6)" ;;
	esac
}

# json FILE EXPR: read a value from a JSON manifest (python3 is always there).
json() {
	python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); v=eval(sys.argv[2],{"d":d}); print(v if not isinstance(v,(list,dict)) else json.dumps(v))' "$1" "$2"
}

# build_stage NAME [DETAIL]: the image build being recorded for the build
# dashboard (BUILD_ID, lib/status.py) has reached a stage; nothing otherwise.
build_stage() {
	[[ -n ${BUILD_ID:-} ]] || return 0
	python3 "$AIROS_CI/lib/status.py" stage "$BUILD_ID" "$@" || true
}

# The arm64 picture libraries (deps/recipes) that Haiku's jpeg, libwebp, tiff,
# jasper, libavif and libicns build features take from
# HAIKU_ARM64_IMAGE_LIBRARIES_DIR, each with its _devel package: the
# translators and usb_webcam's Motion-JPEG decoder.
ARM64_IMAGE_LIBRARY_PACKAGES="libjpeg_turbo libwebp tiff jasper openjpeg dav1d libaom libavif1.0 libicns"

# zstd_build_feature ARCH BUILD SOURCE: before a jam run in the Haiku build
# directory BUILD (tree SOURCE). arm64 builds get the zstd build feature from
# CI's zstd packages (deps/recipes/zstd.sh): packagefs, the boot loader and
# the package kit read zstd packages, and since 28 October 2026 the packages
# the build makes (and the host package tool's default, which the deps and
# apps use) are zstd-compressed too, as on x86_64; arm64 images have read
# zstd since airos-ci d22fef5 (27 October), older installs are reflashed.
# jam takes both settings from the environment (the SDK build has no
# UserBuildConfig). Every jam run in BUILD must have the same setting: jam
# does not compile objects again when only their flags change, so when it
# changes, BUILD's Haiku objects and its host package tool go and are built
# anew (the other host tools stay). Only for a tree that has both settings,
# once the packages exist.
zstd_build_feature() {
	local arch=$1 build=$2 source=$3 dir=$AIROS_ROOT/image-inputs/arm64/zstd state=off
	unset HAIKU_ARM64_ZSTD_PACKAGES_DIR HAIKU_PACKAGE_DEFAULT_COMPRESSION
	[[ $arch == arm64 ]] || return 0
	if grep -q HAIKU_ARM64_ZSTD_PACKAGES_DIR "$source/build/jam/BuildFeatures" \
			&& grep -q HAIKU_PACKAGE_DEFAULT_COMPRESSION "$source/src/tools/package/Jamfile" \
			&& compgen -G "$dir/zstd-[0-9]*-arm64.hpkg" > /dev/null; then
		export HAIKU_ARM64_ZSTD_PACKAGES_DIR=$dir HAIKU_PACKAGE_DEFAULT_COMPRESSION=zstd
		state=zstd-packages
	fi
	if [[ -d $build/objects/haiku && $(cat "$build/zstd-feature" 2>/dev/null || echo off) != "$state" ]]; then
		note "zstd build feature $state: the Haiku objects in $build are built again"
		rm -rf "$build/objects/haiku" "$build"/objects/*/*/*/tools/package
	fi
	mkdir -p "$build"
	echo "$state" > "$build/zstd-feature"
}
