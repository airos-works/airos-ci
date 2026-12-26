#!/usr/bin/env bash
# build-sdk.sh ARCH [REF]
#
# Build airos-works/haiku at REF (default: origin/master) for ARCH (x86_64,
# arm64 or riscv64) and assemble the air/OS cross SDK that app and dependency
# builds use (riscv64: only the image build so far):
#
#   $AIROS_SDK/ARCH/env.sh     CROSS, SYSROOT, TOOLS, MIMEDB, ... (source it)
#   $AIROS_SDK/ARCH/sysroot    boot/system with haiku + haiku_devel, the build
#                              packages (gcc_syslibs, zlib, ...), the private
#                              headers and libshared.a / liblocalestub.a
#   $AIROS_SDK/ARCH/haiku.hpkg   the haiku package itself, and haiku.hpkg.sha256: Summit's
#                              packages are checked on it when no published image is as new
#   $AIROS_SDK/ARCH/revision   the haiku revision (hrev...-g<sha>) it was built from
#
# The Haiku build directory is $AIROS_BUILD/haiku-ARCH, using the source
# worktree $AIROS_SRC/wt/haiku-ARCH; the cross compiler is built on first use
# from airos-works/buildtools at the revision pinned in tools/rock5-itx/sources.json.
# arm64 builds have the zstd build feature (lib/env.sh zstd_build_feature).
# Host tools use --no-full-xattr: attribute data stays in the emulation store
# but each file is tied to it by an xattr hash (not its inode number)
# and parallel jobs cannot pick up each other's stale attributes.
#
# Holds the exclusive lock haiku-ARCH; consumers take it shared (see
# lib/sdk.sh), so the SDK never changes under a running app build.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-sdk.sh x86_64|arm64|riscv64 [ref]}
REF=${2:-origin/master}
TRIPLET=$(haiku_triplet "$ARCH")
CLONE=$AIROS_SRC/haiku
WT=$AIROS_SRC/wt/haiku-$ARCH
BUILD=$AIROS_BUILD/haiku-$ARCH
SDK=$AIROS_SDK/$ARCH
CROSS_DIR=$BUILD/cross-tools-$ARCH

if [[ ${AIROS_LOCKED:-} != haiku-$ARCH ]]; then
	exec env AIROS_LOCKED=haiku-$ARCH flock "$AIROS_LOCKS/haiku-$ARCH.lock" "$0" "$@"
fi

update_sources() {
	note "sources: $HAIKU_REPO $REF"
	build_stage "Haiku sources" "$REF"
	# Both architectures can start on a fresh worker at once. Serialize the
	# initial clone as well as later fetches. Keep tags for the hrev revision.
	with_lock haiku-clone bash -c \
		'[[ -d $2/.git ]] || git clone -q "$1" "$2"' _ "$HAIKU_REPO" "$CLONE"
	# Only one job fetches at a time; worktrees of other arches are untouched.
	with_lock haiku-clone git -C "$CLONE" fetch -q --tags --prune --force origin
	if [[ $REF =~ ^[0-9a-f]{40}$ ]]; then
		# An exact commit (CI passes the pushed one): fetch it if needed.
		git -C "$CLONE" cat-file -e "$REF^{commit}" 2>/dev/null \
			|| with_lock haiku-clone git -C "$CLONE" fetch -q origin "$REF"
	elif [[ $REF == origin/* ]]; then
		# A branch: GitHub can serve a fetch from a replica that has not seen
		# the latest push yet, so insist on what ls-remote reports.
		local want attempt
		want=$(git -C "$CLONE" ls-remote origin "refs/heads/${REF#origin/}" | cut -f1)
		for attempt in 1 2 3 4 5 6; do
			[[ -z $want || $(git -C "$CLONE" rev-parse "$REF") == "$want" ]] && break
			sleep $((attempt * 5))
			with_lock haiku-clone git -C "$CLONE" fetch -q --force origin
		done
	fi
	SHA=$(git -C "$CLONE" rev-parse --verify "$REF^{commit}")
	if [[ ! -d $WT ]]; then
		mkdir -p "$(dirname "$WT")"
		with_lock haiku-clone git -C "$CLONE" worktree add -q --detach "$WT" "$SHA"
	else
		# The build's attribute emulation sets user.haiku.id on source files
		# (headers it packages), which changes their ctime; a forced checkout
		# then rewrote every such file although its content was the same, and
		# the new mtimes of SupportDefs.h, math.h and others rebuilt all
		# ~13 000 targets each time (and filled the attribute store with the
		# rewritten files' new IDs). Refreshing the index first leaves
		# unchanged files alone.
		git -C "$WT" update-index -q --refresh > /dev/null || true
		git -C "$WT" checkout -q --detach --force "$SHA"
		git -C "$WT" clean -qfdx
	fi
	REVISION=$(git -C "$WT" describe --tags --match 'hrev*' --long 2>/dev/null || true)
	[[ $REVISION == hrev* ]] || die "no hrev tag reachable from $SHA (shallow clone?)"
	echo "revision: $REVISION ($SHA)"
}

update_buildtools() {
	local pin
	pin=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["buildtools_revision"])' \
		"$WT/tools/rock5-itx/sources.json")
	with_lock buildtools bash -c \
		'[[ -d $2/.git ]] || git clone -q "$1" "$2"' _ "$BUILDTOOLS_REPO" "$AIROS_SRC/buildtools"
	if ! git -C "$AIROS_SRC/buildtools" cat-file -e "$pin^{commit}" 2>/dev/null; then
		git -C "$AIROS_SRC/buildtools" fetch -q origin
	fi
	BUILDTOOLS_PIN=$pin
	if [[ ! -x $AIROS_TOOLCHAIN/bin/jam ]]; then
		note "jam"
		with_lock buildtools bash -c "cd '$AIROS_SRC/buildtools' && git checkout -q '$pin' \
			&& cd jam && make -s && ./jam0 -sBINDIR='$AIROS_TOOLCHAIN/bin' install"
	fi
}

configure_build() {
	mkdir -p "$BUILD"
	cd "$BUILD"
	# The fork's build/scripts/build_cross_tools_gcc4 configures them (the
	# default GNU hash tables of haiku#200, for one): a change of it rebuilds
	# them as a new buildtools pin does.
	local script
	script=$(sha256sum "$WT/build/scripts/build_cross_tools_gcc4" | cut -c1-16)
	if [[ ! -x $CROSS_DIR/bin/$TRIPLET-gcc ]] \
			|| [[ $(cat "$CROSS_DIR/.buildtools-revision" 2>/dev/null) != "$BUILDTOOLS_PIN" ]] \
			|| [[ $(cat "$CROSS_DIR/.cross-tools-script" 2>/dev/null) != "$script" ]]; then
		note "cross tools $ARCH (buildtools $BUILDTOOLS_PIN)"
		build_stage "cross tools" "GCC and binutils for $ARCH"
		with_lock buildtools git -C "$AIROS_SRC/buildtools" checkout -q "$BUILDTOOLS_PIN"
		rm -rf "$CROSS_DIR"
		"$WT/configure" --distro-compatibility compatible --no-full-xattr \
			--cross-tools-source "$AIROS_SRC/buildtools" --build-cross-tools "$ARCH" -j"$JOBS"
		echo "$BUILDTOOLS_PIN" > "$CROSS_DIR/.buildtools-revision"
		echo "$script" > "$CROSS_DIR/.cross-tools-script"
	elif ! grep -q "^#c $WT/configure" build/BuildConfig 2>/dev/null \
			|| ! grep -q -- '--no-full-xattr' build/BuildConfig; then
		note "configure $ARCH"
		"$WT/configure" --distro-compatibility compatible --no-full-xattr \
			--cross-tools-prefix "$CROSS_DIR/bin/$TRIPLET-"
	fi
	# CI builds use their own UserBuildConfig (images/); the SDK needs none.
	rm -f UserBuildConfig
}

build_haiku() {
	# arm64: the zstd build feature (lib/env.sh zstd_build_feature), with the
	# zstd packages deps/recipes/zstd.sh builds against the SDK there is (a
	# first SDK is built without it; the next build then has it)
	if [[ $ARCH == arm64 && -f $SDK/env.sh ]]; then
		build_stage "zstd" "deps/recipes/zstd.sh"
		local force=0
		compgen -G "$AIROS_ROOT/image-inputs/arm64/zstd/zstd-[0-9]*-arm64.hpkg" > /dev/null || force=1
		FORCE=$force "$AIROS_CI/deps/build-deps.sh" arm64 zstd
	fi
	zstd_build_feature "$ARCH" "$BUILD" "$WT"
	# arm64: libbnetapi's HTTPS (and Terminal's TermCrypto) from CI's OpenSSL,
	# as images/build-image.sh has it. The image builds share this build
	# directory and jam does not notice changed compiler flags: an SDK build
	# without it linked Terminal from an object an image build had compiled
	# with OpenSSL, and failed.
	unset HAIKU_ARM64_OPENSSL_PACKAGE
	if [[ $ARCH == arm64 ]] && grep -qF HAIKU_ARM64_OPENSSL_PACKAGE "$WT/build/jam/BuildFeatures"; then
		HAIKU_ARM64_OPENSSL_PACKAGE=$(ls "$AIROS_PACKAGES"/arm64/airos_openssl-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $HAIKU_ARM64_OPENSSL_PACKAGE ]] || die "no airos_openssl package for arm64 (deps/recipes/openssl.sh)"
		export HAIKU_ARM64_OPENSSL_PACKAGE
	fi
	# arm64: the picture libraries (HAIKU_ARM64_IMAGE_LIBRARIES_DIR) from the
	# pool, as images/build-image.sh has them, for the same reason: the image
	# builds compile usb_webcam with HAVE_LIBJPEG, and an SDK build that had to
	# link the add-on again (haiku e776682436 changed libroot) linked it
	# without libjpeg and failed. Without the packages (a first build) the
	# feature stays off, and the image build stops for them anyway.
	unset HAIKU_ARM64_IMAGE_LIBRARIES_DIR
	if [[ $ARCH == arm64 ]] && grep -qF HAIKU_ARM64_IMAGE_LIBRARIES_DIR "$WT/build/jam/BuildFeatures"; then
		local imagelibs=$AIROS_ROOT/image-inputs/arm64/imagelibs name package file missing=
		rm -rf "$imagelibs"
		mkdir -p "$imagelibs"
		for name in $ARM64_IMAGE_LIBRARY_PACKAGES; do
			for package in "$name" "${name}_devel"; do
				file=$(ls "$AIROS_PACKAGES/arm64/$package"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
				if [[ -n $file ]]; then
					cp "$file" "$imagelibs/"
				else
					missing+=" $package"
				fi
			done
		done
		if [[ -z $missing ]]; then
			export HAIKU_ARM64_IMAGE_LIBRARIES_DIR=$imagelibs
		else
			note "no picture library packages in the pool:$missing (deps/recipes); their build features stay off"
		fi
	fi
	prune_attributes "$BUILD"
	note "jam: haiku packages and host tools ($ARCH)"
	build_stage "Haiku packages" "jam haiku.hpkg haiku_devel.hpkg"
	cd "$BUILD"
	"$AIROS_CI/lib/compiler-flags.sh" "$BUILD" "$ARCH" "$CROSS_DIR"
	jam -q -j"$JOBS" haiku.hpkg haiku_devel.hpkg \
		'<build>rc' '<build>xres' '<build>mimeset' '<build>resattr' '<build>rm_attrs' \
		'<build>package' '<build>settype' '<build>setversion' '<build>copyattr' \
		'<build>catattr' '<build>package_repo' '<mimedb>mime_db'
}

assemble_sdk() {
	note "SDK $SDK"
	build_stage "SDK" "sysroot and host tools"
	local new=$SDK.new root
	rm -rf "$new"
	root=$new/sysroot/boot/system
	mkdir -p "$root"
	local pkgdir=$BUILD/objects/haiku/$ARCH/packaging/packages
	local package=$BUILD/objects/linux/$(uname -m)/release/tools/package/package
	"$package" extract -C "$root" "$pkgdir/haiku.hpkg"
	"$package" extract -C "$root" "$pkgdir/haiku_devel.hpkg"
	cp "$pkgdir/haiku.hpkg" "$new/haiku.hpkg"
	(cd "$new" && sha256sum haiku.hpkg > haiku.hpkg.sha256)
	# The build packages the Haiku build links against (gcc_syslibs, zlib, ...).
	local dir
	for dir in "$BUILD"/build_packages/*; do
		[[ $dir == *_source-* ]] && continue
		cp -a "$dir"/. "$root"/
	done
	rm -f "$root/.PackageInfo"
	# arm64's zstd feature extracts zstd_source into its package's directory
	rm -rf "$root/develop/sources"
	# Private headers (AirShot, AirTime, Kiri use them; haiku_devel carries
	# libshared.a and liblocalestub.a already).
	mkdir -p "$root/develop/headers"
	cp -a "$WT/headers/private" "$root/develop/headers/"
	# C++ exceptions: link libgcc_s ahead of libgcc's private unwinder copy.
	# And GNU hash tables next to the SysV ones in everything linked with it
	# (the runtime loader rejects missing symbols by their Bloom filter,
	# haiku#200).
	printf '*libgcc:\n-lgcc_s -lgcc\n\n*link:\n+ --hash-style=both\n\n' \
		> "$new/shared-unwinder.specs"
	local tools=$BUILD/objects/linux/$(uname -m)/release/tools
	cat > "$new/env.sh" <<EOF
# air/OS $ARCH cross SDK, from airos-works/haiku $REVISION ($SHA)
AIROS_ARCH=$ARCH
HAIKU_REVISION=$REVISION
HAIKU_SHA=$SHA
HAIKU_BUILD=$BUILD
HAIKU_SOURCE=$WT
CROSS=$CROSS_DIR/bin/$TRIPLET-
TRIPLET=$TRIPLET
SYSROOT=$SDK/sysroot
TOOLS=$tools
ATTRS=$BUILD/attributes
MIMEDB=$BUILD/objects/common/data/mime_db/mime_db
UNWIND_SPECS=$SDK/shared-unwinder.specs
EOF
	echo "$REVISION" > "$new/revision"
	rm -rf "$SDK.old"
	[[ -e $SDK ]] && mv "$SDK" "$SDK.old"
	mv "$new" "$SDK"
	# The specs path inside env.sh names the final location.
	rm -rf "$SDK.old"
	echo "SDK ready: $SDK ($REVISION)"
}

mkdir -p "$AIROS_SRC" "$AIROS_BUILD" "$AIROS_SDK"
update_sources
update_buildtools
configure_build
build_haiku
assemble_sdk
