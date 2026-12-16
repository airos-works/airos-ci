#!/usr/bin/env bash
# build-image.sh TARGET [REF]
#
# Build an air/OS release image from airos-works/haiku at REF (default
# origin/master) with the tree's CI image definitions
# (tools/airos/ci/UserBuildConfig) and the packages in the air/OS package pool:
#
#   x86_64  airos-x86_64.iso   hybrid ISO (USB stick or CD), EFI and BIOS
#   arm64   airos-arm64.iso    hybrid ISO with an EFI system partition
#                              (ROCK 5 ITX and other UEFI arm64 machines)
#   rpi4    airos-rpi4.img     Raspberry Pi 4 and 5 SD card image (one image for
#                              both, and the 400, 500, CM4 and CM5), boots directly
#   cubie   airos-cubie.img    Radxa Cubie A7S SD card with its boot chain
#   apple   airos-apple.img    Apple Silicon Macs with the M1 (Mac mini,
#                              MacBook Air, 13" MacBook Pro, iMac): a bare
#                              BFS partition image (4 KiB blocks, grows into
#                              its partition) to be copied into a partition
#                              named airOS, beside airos-apple-loader.efi,
#                              the EFI loader for the Mac's EFI system
#                              partition (the tree's
#                              docs/apple-silicon/INSTALL.md). The tree's
#                              @apple-airos profile as a product image (no
#                              lab settings: APPLE_PRODUCT_IMAGE), from the
#                              arm64 build directory and inputs, plus the
#                              M1's GPU user land. No release yet: no System
#                              Updater feed.
#   riscv64 airos-riscv64.img  SD card for RISC-V boards with UEFI firmware,
#                              with the boot chain of the ClockworkPi uConsole
#                              and DevTerm R-01 (Allwinner D1). The system as
#                              the tree builds it, with HaikuPorts' riscv64
#                              packages and rclone: none of the applications
#                              below exist for riscv64. Built and smoke-tested, but not
#                              published (the workflow skips its publishing
#                              steps, and it is no release: no System Updater
#                              feed), until it has been tried on the R-01.
#
# The image (xz-compressed, with SHA-256 sums and a manifest of everything that
# went in) is published to $AIROS_ARTIFACTS/images/TARGET/<stamp>/ and
# $AIROS_ARTIFACTS/images/TARGET/latest, which the build server serves over
# HTTP. The build is recorded for the build dashboard (lib/status.py,
# $AIROS_DATA/builds); CLEAN=1 builds Haiku from scratch. The x86_64 image also
# rebuilds the NVIDIA driver, accelerant and NVDEC, and the AMD driver
# amdgpu_drm with its firmware package, from the same Haiku tree.
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

TARGET=${1:?usage: build-image.sh x86_64|arm64|rpi4|cubie|riscv64|apple [ref]}
REF=${2:-origin/master}
case $TARGET in
	x86_64) ARCH=x86_64 PROFILE=nightly-airos-x86_64 JAM_TARGET= IMAGE=airos-x86_64.iso ;;
	arm64)  ARCH=arm64 PROFILE=airos-arm64 JAM_TARGET= IMAGE=airos-arm64.iso ;;
	rpi4)   ARCH=arm64 PROFILE=airos-rpi4 JAM_TARGET=airos-rpi-image IMAGE=airos-rpi4.img ;;
	cubie)  ARCH=arm64 PROFILE=airos-cubie JAM_TARGET= IMAGE=airos-cubie.img ;;
	riscv64) ARCH=riscv64 PROFILE=airos-riscv64 JAM_TARGET= IMAGE=airos-riscv64.img ;;
	apple)  ARCH=arm64 PROFILE=apple-airos JAM_TARGET= IMAGE=airos-apple.img ;;
	*) die "unknown target $TARGET" ;;
esac
# The build's record for the build dashboard (lib/status.py): opened before the
# wait for the lock, unless whoever started the build opened it (BUILD_ID), and
# the output goes to its log as well.
# (A record that cannot be written never stops the build.)
if [[ -z ${BUILD_ID:-} ]]; then
	BUILD_ID=$(python3 "$AIROS_CI/lib/status.py" begin "$TARGET" --ref "$REF" \
		${CLEAN:+--clean} 2>/dev/null) || BUILD_ID=
	export BUILD_ID
fi
if [[ -n $BUILD_ID && -z ${BUILD_LOGGING:-} ]]; then
	export BUILD_LOGGING=1
	exec > >(tee -a "$AIROS_DATA/builds/$BUILD_ID/log.txt") 2>&1
	python3 "$AIROS_CI/lib/status.py" set "$BUILD_ID" "pid=$$" || true
fi

# The whole build holds the architecture's lock: it updates the SDK's worktree
# and build directory (the Pi build shares the arm64 worktree and compiler).
if [[ ${AIROS_LOCKED:-} != haiku-$ARCH ]]; then
	build_stage "waiting for the build server" "another $ARCH build or job holds the $ARCH tree"
	exec env AIROS_LOCKED=haiku-$ARCH flock "$AIROS_LOCKS/haiku-$ARCH.lock" "$0" "$@"
fi
trap 'status=$?; [[ $status == 0 || -z $BUILD_ID ]] \
	|| python3 "$AIROS_CI/lib/status.py" end "$BUILD_ID" failed "exit=$status"' EXIT

# CLEAN=1: a build from scratch: the Haiku objects of the architecture (and the
# Pi's) go first, so jam builds everything again (cross tools are kept).
if [[ ${CLEAN:-0} == 1 ]]; then
	build_stage "cleaning" "removing the $ARCH build objects"
	rm -rf "$AIROS_BUILD/haiku-$ARCH/objects" "$AIROS_BUILD/haiku-$ARCH/generated"
	[[ $TARGET == x86_64 || $TARGET == arm64 ]] || rm -rf "$AIROS_BUILD/haiku-$TARGET/objects" "$AIROS_BUILD/haiku-$TARGET/generated"
fi

# The applications every image carries (Summit is the default browser; Snap
# is in the Deskbar menu's Demos folder, airImager, the image writer, in its
# Utilities folder; airCal, calendars and to-dos, and Photos, the photo
# library, in Applications), and the ones built here at the pins in
# apps/office.lock.json and media.lock.json for the Office and Media folders.
IMAGE_APPS=(summit summit_webkit amp airtime kiri airshot burrow snap airimager aircal photos)
PINNED_SETS=(office media developer)
# HaikuWebKit's BWebView API on Summit's engine (Summit's legacy/, built by
# the Summit pipeline), in place of HaikuPorts' haikuwebkit: it provides and
# replaces haikuwebkit and haikuwebkit_devel, so WebPositive and other
# programs built for HaikuWebKit run on the engine the image has, and pkgman
# does not fetch HaikuPorts' (an old engine, 43 MB) for them.
IMAGE_APPS+=(summit_webkitlegacy)
# First-boot setup (whole SD card, time zone) of the SD card images
[[ $TARGET != rpi4 && $TARGET != cubie ]] || IMAGE_APPS+=(rpi_installer)
# AirPins, the GPIO tool of the boards' pin headers
[[ $TARGET != rpi4 && $TARGET != cubie ]] || IMAGE_APPS+=(airpins)
# Aurora needs Node.js: HaikuPorts' nodejs22 on x86_64 (below), airos-ci's
# (deps/recipes/nodejs22.sh, in the pool) on arm64. Proton Mail Bridge links
# HaikuPorts' Qt on x86_64 and carries its own on arm64. Mail replaces Haiku's
# (the tree leaves Haiku's Mail out of x86_64 and arm64 images); arm64 images
# get it below, once the tree is known.
IMAGE_APPS+=(aurora)
# AirTop (system monitor), and Code - OSS and GitHub Desktop on Aurora (on
# x86_64 they require HaikuPorts' ripgrep and git, which come in with the
# requires below; arm64 images get git from deps/recipes/git.sh, below).
IMAGE_APPS+=(airtop code_oss github_desktop)
# pgAdmin 4 on Aurora, with its own Python environment: arm64 images get
# Python 3.12 and the PostgreSQL client from deps/recipes (below). Not on
# x86_64: its 183 MB package took the ISO's .xz past GitHub's 2 GiB limit
# per release file (the owner's choice, 2026-12-17). It stays in the pool.
[[ $TARGET == x86_64 ]] || IMAGE_APPS+=(pgadmin4)
# Signal Desktop on Aurora, in the Deskbar's Applications folder (its
# package's own link): libsignal and SQLCipher are in its package; calls are
# not available (RingRTC is WebRTC).
IMAGE_APPS+=(signal_desktop)
# The Docker stack (the docker, compose and docker_desktop app jobs): the CLI,
# the Engine with containerd and the buildx plugin, Compose, and Docker
# Desktop, which joins the three above in the Deskbar's Developer folder.
IMAGE_APPS+=(docker_cli docker_engine containerd docker_buildx docker_compose dockerdesktop)
# The Linux VM that runs containers from Linux images (built by the docker
# job): NVMM on x86_64, emulation (TCG, much slower) on arm64.
IMAGE_APPS+=(linuxvm)
# riscv64: none of them is built for it; of the pool it takes rclone only
# (below).
if [[ $ARCH == riscv64 ]]; then
	IMAGE_APPS=()
	PINNED_SETS=()
fi
# airDroid: Android apps in a Linux VM on NVMM (Waydroid's model; its own CI
# job), x86_64 only: arm64 has no hypervisor. Android itself (about 1 GB) is
# downloaded on its first start. It needs BFS's gap fix (haiku 4879942cdc):
# before it, the guest's disk image came out corrupt.
[[ $TARGET != x86_64 ]] || IMAGE_APPS+=(airdroid)
if [[ $TARGET == x86_64 ]]; then
	PINNED_SETS+=(bridge mail)
elif [[ $ARCH == arm64 ]]; then
	PINNED_SETS+=(bridge)
	IMAGE_APPS+=(nodejs22)
fi
# Every one of them is required: stop now, before the long builds, rather than
# publish an image without an application.
missing=()
for app in "${IMAGE_APPS[@]}"; do
	compgen -G "$AIROS_PACKAGES/$ARCH/$app-[0-9]*-$ARCH.hpkg" > /dev/null || missing+=("$app")
done
[[ ${#missing[@]} -eq 0 ]] || die "not in the package pool $AIROS_PACKAGES/$ARCH: ${missing[*]}"
# Proton VPN, in every image (x86_64 and arm64 builds are in the pool); the
# copy below stops the image if it is missing.
[[ $ARCH == riscv64 ]] || IMAGE_APPS+=(proton_vpn)

# 1. Haiku at REF: the SDK build updates the worktree and the build directory
#    of the architecture and builds haiku.hpkg and the host tools.
build_stage "Haiku and the SDK"
"$AIROS_CI/sdk/build-sdk.sh" "$ARCH" "$REF"
. "$AIROS_SDK/$ARCH/env.sh"
# arm64 (ROCK 5, Pi, Cubie): Mail, with the base ICU and the Summit engine's
# libraries (apps/build-app-packages.sh mail_arm64_deps), where the tree leaves
# Haiku's Mail out of arm64 images; an older tree's would be a second apps/Mail.
if [[ $ARCH == arm64 ]] && grep -qF '$(TARGET_ARCH) = arm64 {' \
		"$HAIKU_SOURCE/build/jam/images/definitions/regular"; then
	PINNED_SETS+=(mail)
fi

# x86_64: the NVIDIA driver, its accelerant and the NVDEC add-on are not built
# by jam; build them from this same Haiku revision (deps/build-nvidia.sh, under
# this build's lock; about 20 s when little changed).
if [[ $TARGET == x86_64 ]]; then
	build_stage "NVIDIA driver" "nvidia_rm, accelerant, NVDEC"
	"$AIROS_CI/deps/build-nvidia.sh"
	# and the AMD driver, amdgpu_drm, and its firmware: packages for
	# system/packages (deps/build-amdgpu.sh; the accelerant is in haiku.hpkg)
	build_stage "AMD driver" "amdgpu_drm, amdgpu firmware"
	"$AIROS_CI/deps/build-amdgpu.sh"
	# and Qt: HaikuPorts' qt6_base with air/OS's Haiku platform plugin, which
	# draws at the desktop's density (deps/build-qt-airos.sh)
	build_stage "Qt" "qt6_base with the air/OS platform plugin"
	"$AIROS_CI/deps/build-qt-airos.sh"
	# and libvpx with x86-64 code and VP9's high bit depth, ahead of
	# HaikuPorts' generic build (deps/build-libvpx.sh; once per version)
	build_stage "libvpx" "VP8/VP9 with SIMD and 10-bit VP9"
	"$AIROS_CI/deps/build-libvpx.sh"
	# and NVK (Vulkan on nvidia_rm) and the Zink OpenGL renderer on it, against
	# this Haiku revision (deps/build-nvk.sh, build-zink.sh; their build trees
	# are kept, so ninja rebuilds only what the new headers or pins change)
	build_stage "NVK" "Vulkan for NVIDIA"
	"$AIROS_CI/deps/build-nvk.sh"
	build_stage "Zink" "OpenGL on Vulkan for NVIDIA"
	"$AIROS_CI/deps/build-zink.sh"
fi
# The recipes of the picture libraries arm64 images carry (below)
IMAGE_LIBRARIES="libjpeg_turbo libwebp tiff jasper openjpeg dav1d libaom libavif libicns"
# arm64: libpng and FreeType for the system, which Haiku's arm64 repository
# has not (libpng) or only as the bootstrap FreeType 2.6.3, and HarfBuzz,
# which FreeType loads at run time (deps/recipes/libpng.sh, freetype.sh,
# harfbuzz.sh, under this build's lock; nothing to do while the fork pins and
# the recipes stay the same).
if [[ $ARCH == arm64 ]]; then
	build_stage "libpng, FreeType and HarfBuzz" "deps/recipes/libpng.sh, freetype.sh, harfbuzz.sh"
	"$AIROS_CI/deps/build-deps.sh" arm64 libpng freetype harfbuzz
	# and the libraries of the picture translators x86_64 has from HaikuPorts
	# (JPEG, WebP, TIFF, JPEG 2000, AVIF and ICNS), under HaikuPorts' names
	# (deps/recipes/libjpeg_turbo.sh, libwebp.sh, tiff.sh, jasper.sh,
	# openjpeg.sh, dav1d.sh, libaom.sh, libavif.sh, libicns.sh)
	build_stage "picture libraries" "libjpeg-turbo, libwebp, libtiff, JasPer, OpenJPEG, dav1d, libaom, libavif, libicns"
	"$AIROS_CI/deps/build-deps.sh" arm64 $IMAGE_LIBRARIES
	# and OpenSSH (ssh, sshd) with its libedit, and git with nano (its
	# editor; GitHub Desktop and Code - OSS need git), which x86_64 has from
	# HaikuPorts; under HaikuPorts' names (deps/recipes/libedit.sh,
	# openssh.sh, nano.sh, git.sh)
	build_stage "OpenSSH and git" "deps/recipes/libedit.sh, openssh.sh, nano.sh, git.sh"
	"$AIROS_CI/deps/build-deps.sh" arm64 libedit openssh nano git
	# and what pgAdmin 4 runs on: libffi, Python 3.12 and PostgreSQL's
	# client (deps/recipes/libffi.sh, python312.sh, postgresql18.sh)
	build_stage "Python and PostgreSQL" "deps/recipes/libffi.sh, python312.sh, postgresql18.sh"
	"$AIROS_CI/deps/build-deps.sh" arm64 libffi python312 postgresql18
	# and ICU 74 and ncurses in place of the repository's bootstrap builds,
	# whose libicuuc, libicui18n, libicuio and libncurses++w carry private
	# copies of the unwinder (a C++ exception through them ended the
	# program), and bison, whose bootstrap build is an x86-64 Linux program
	# (haiku#342); x86_64 images have HaikuPorts' bison
	build_stage "ICU, ncurses and bison" "deps/recipes/icu74.sh, ncurses6.sh, bison.sh"
	"$AIROS_CI/deps/build-deps.sh" arm64 icu74 ncurses6 bison
fi
# ROCK 5 and Pi: the GL stack (Panfrost; V3D and V3DV) against this Haiku
# revision, which also refuses a Mali CSF ABI that differs from the tree's
# driver (deps/build-gl.sh; incremental like NVK). The Cubie's comes from
# deps/build-cubie.sh below.
if [[ $TARGET == arm64 || $TARGET == rpi4 || $TARGET == apple ]]; then
	build_stage "GL stack" "Mesa Panfrost, V3D and V3DV, libglvnd, GLU"
	"$AIROS_CI/deps/build-gl.sh"
fi

BUILD=$HAIKU_BUILD
if [[ $TARGET == rpi4 || $TARGET == cubie ]]; then
	# Its own build directory (its own UserBuildConfig) with the arm64 compiler.
	BUILD=$AIROS_BUILD/haiku-$TARGET
fi

WORK=$AIROS_WORK/image-$TARGET
rm -rf "$WORK"
mkdir -p "$WORK"/{packages,fonts,freetype,libpng,imagelibs,ffmpeg,mupdf,libs,egl,demos,apps,firmware,add-ons}

# 2. The inputs.
note "inputs"
build_stage "inputs" "packages, GL stacks, firmware"
pool=$AIROS_PACKAGES/$ARCH
any=$AIROS_PACKAGES/any
# HaikuPorts packages for jam to install (AIROS_CI_SYSTEM_PACKAGES)
system_packages=()
# x86_64: HaikuPorts packages that replace the build system list's older builds
replaced=()
optional=()
for app in "${IMAGE_APPS[@]}"; do
	file=$(ls "$pool/$app"-[0-9]*-"$ARCH".hpkg 2>/dev/null | head -n 1 || true)
	[[ -n $file ]] || die "$app left the package pool during the build"
	cp "$file" "$WORK/packages/"
done
# rclone, on every target, riscv64 too (Go cross-compiles it; of the SDK it
# takes the package tool only): the command, and the engine of Cloud Storage,
# the tree's preferences panel and cloud_storage_server. From the fork pinned
# in forks/forks.lock.json (deps/build-rclone.sh, under this build's lock;
# nothing to do while the pin and the script stay the same).
build_stage "rclone" "deps/build-rclone.sh"
"$AIROS_CI/deps/build-rclone.sh" "$ARCH"
file=$(ls "$pool"/rclone-[0-9]*-"$ARCH".hpkg 2>/dev/null | head -n 1 || true)
[[ -n $file ]] || die "deps/build-rclone.sh left no rclone package in $pool"
cp "$file" "$WORK/packages/"
# Office, Media and Developer are part of every release image: build-pinned.sh stops the
# image (and verify-pinned.sh checks it again) instead of silently publishing
# one without a requested application.
for set in "${PINNED_SETS[@]}"; do
	build_stage "${set^}" "$(json "$AIROS_CI/apps/$set.lock.json" \
		'", ".join(e["binary"] for e in d.values() if "binary" in e)')"
	"$AIROS_CI/apps/build-pinned.sh" "$set" "$ARCH" "$WORK/packages"
	"$AIROS_CI/images/verify-pinned.sh" "$TOOLS/package/package" "$ARCH" "$WORK/packages" "$set"
done
# Libraries and system components CI builds (airos_*, rock5_ffmpeg,
# wpa_supplicant, ...) and firmware: architecture-neutral packages, and on
# arm64 HaikuPorts' Wi-Fi firmware (deps/build-firmware.sh).
for file in "$pool"/airos_*-"$ARCH".hpkg "$pool"/rock5_*-"$ARCH".hpkg \
		"$pool"/wpa_supplicant-*-"$ARCH".hpkg "$pool"/*_wifi_firmwares-*-any.hpkg "$any"/*.hpkg; do
	[[ $ARCH != riscv64 && -e $file ]] && cp "$file" "$WORK/packages/"
done
if [[ $ARCH == x86_64 ]]; then
	# The applications' x86_64 requirements that the build system's HaikuPorts
	# list lacks (the others come with AddHaikuImageSystemPackages), and what
	# summit_webkit's private Mesa needs: LLVM 21 (llvmpipe) and the Vulkan
	# loader (zink); what the AMD GPU user land needs besides (libelf, and
	# Wayland with Haiku's in-process Wayland server for Vulkan windows); and
	# the Wi-Fi firmware Haiku's image leaves out (Intel cards such as the
	# X399's AX210, Ralink, Realtek); and the CPU video encoders
	# MediaConverter opens for H.264, H.265 and AV1 when no GPU can make them
	# (x264, x265, SVT-AV1); and the color emoji font Terminal draws emoji
	# with (noto_emoji_color); and Noto for the scripts noto leaves out
	# (noto_regional: Arabic, Hebrew, the Indic scripts, Thai, Armenian,
	# Georgian, Ethiopic, ...), which web pages fall back to.
	AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK "$AIROS_CI/deps/haikuports.py" fetch --no-deps \
		x86_64 taglib2 scintilla lexilla lzo lz4 llvm21_libs vulkan_loader \
		libelf wayland wayland_server libffi \
		intel_wifi_firmwares ralink_wifi_firmwares realtek_wifi_firmwares \
		x264 x265 svt_av13 noto_emoji_color noto_regional | xargs -r cp -t "$WORK/packages/"
	# MuPDF for Quick Look's document preview (HAIKU_MUPDF_PACKAGES_DIR: the
	# tree's BuildFeatures compiles the add-on against mupdf_devel), and mupdf
	# with its jbig2dec in the image; the build system's HaikuPorts list lacks
	# all three.
	for source in $(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
			"$AIROS_CI/deps/haikuports.py" fetch --no-deps x86_64 mupdf mupdf_devel jbig2dec); do
		cp "$source" "$WORK/mupdf/"
		[[ $source == */mupdf_devel-* ]] || cp "$source" "$WORK/packages/"
	done
	[[ $(ls "$WORK/mupdf" | wc -l) == 3 ]] || die "expected the mupdf, mupdf_devel and jbig2dec packages"
	# Vision: HaikuPorts' build with its Deskbar entry in the menu's Utilities
	# folder, for a tree whose UserBuildConfig then keeps the repository's
	# Vision (in the nightly profile) out of the image.
	if grep -q "^rule SuppressHaikuImagePackages" "$HAIKU_SOURCE/build/jam/ImageRules"; then
		"$AIROS_CI/deps/deskbar-repack.sh" x86_64 vision Utilities "$WORK/packages" > /dev/null
	fi
elif [[ $ARCH == arm64 ]]; then
	# curl and Summit use /boot/system/data/ssl/CARootCertificates.pem.
	# HaikuPorts' architecture-neutral packages go in as they are (zstd):
	# arm64 images read zstd since 27 October 2026.
	ca_source=$(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
		"$AIROS_CI/deps/haikuports.py" fetch --no-deps x86_64 ca_root_certificates)
	[[ -f $ca_source && $ca_source == *-any.hpkg ]] \
		|| die "expected one architecture-neutral CA certificate package"
	# The architecture-neutral pool may already contain an older bundle.
	rm -f "$WORK/packages/"ca_root_certificates-*-any.hpkg
	cp "$ca_source" "$WORK/packages/"
	# The system fonts. app_server defaults to Noto Sans and, for the fixed
	# font, Noto Sans Mono; x86_64 images carry HaikuPorts' noto and the CJK
	# fallback noto_sans_cjk_jp. The arm64 repository has only the bootstrap
	# noto (2017, without Noto Sans Mono), with which the fixed font falls back
	# to a proportional serif. They go in as system packages of their own
	# (AIROS_CI_FONTS): they satisfy the haiku package's noto requirement, so
	# jam leaves the bootstrap noto out.
	for source in $(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
			"$AIROS_CI/deps/haikuports.py" fetch --no-deps x86_64 noto noto_sans_cjk_jp); do
		[[ $source == *-any.hpkg ]] || die "$source is not architecture-neutral"
		cp "$source" "$WORK/fonts/"
	done
	[[ $(ls "$WORK/fonts" | wc -l) == 2 ]] || die "expected the noto and noto_sans_cjk_jp packages"
	# The color emoji font Terminal draws emoji with and Noto for the scripts
	# noto leaves out (noto_regional: Arabic, Hebrew, the Indic scripts, Thai,
	# ...); nothing requires them, so they go in with the other packages.
	for name in noto_emoji_color noto_regional; do
		source=$(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
			"$AIROS_CI/deps/haikuports.py" fetch --no-deps x86_64 $name)
		[[ -f $source && $source == *-any.hpkg ]] \
			|| die "expected one architecture-neutral $name package"
		cp "$source" "$WORK/packages/"
	done
	# FreeType (above) as HAIKU_ARM64_FREETYPE_PACKAGES_DIR: the tree's
	# BuildFeatures compiles Haiku against freetype_devel and its Jamfile puts
	# the freetype package in the image instead of the bootstrap one.
	for name in freetype freetype_devel; do
		file=$(ls "$pool/$name"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $file ]] || die "no $name package in $pool (deps/recipes/freetype.sh)"
		cp "$file" "$WORK/freetype/"
	done
	# HarfBuzz (above), which x86_64 images have from HaikuPorts: FreeType
	# dlopen()s it.
	file=$(ls "$pool"/harfbuzz-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
	[[ -n $file ]] || die "no harfbuzz package in $pool (deps/recipes/harfbuzz.sh)"
	cp "$file" "$WORK/packages/"
	# OpenSSH, libedit, nano and git (above): x86_64 images have them from
	# HaikuPorts, and every arm64 image must have ssh and git too.
	for name in libedit openssh nano git; do
		file=$(ls "$pool/$name"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $file ]] || die "no $name package in $pool (deps/recipes/$name.sh)"
		cp "$file" "$WORK/packages/"
	done
	# libffi, Python 3.12 and PostgreSQL's client (above), for pgAdmin 4
	for name in libffi python3.12 postgresql18; do
		file=$(ls "$pool/$name"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $file ]] || die "no $name package in $pool (deps/recipes: libffi.sh, python312.sh, postgresql18.sh)"
		cp "$file" "$WORK/packages/"
	done
	# ICU 74, ncurses and bison (above), which the tree's UserBuildConfig
	# puts in the image instead of the repository's (an older tree would
	# carry both); the image build adds bison's m4 from the repository.
	if grep -qF AIROS_CI_BASE_PACKAGES "$HAIKU_SOURCE/tools/airos/ci/UserBuildConfig"; then
		for name in icu74 ncurses6 bison; do
			file=$(ls "$pool/$name"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
			[[ -n $file ]] || die "no $name package in $pool (deps/recipes/$name.sh)"
			cp "$file" "$WORK/packages/"
		done
	fi
	# Zstandard: the zstd build feature (lib/env.sh zstd_build_feature, the
	# same for the SDK's build) has haiku require libzstd, the zstd package.
	zstd_build_feature "$ARCH" "$BUILD" "$HAIKU_SOURCE"
	if [[ -n ${HAIKU_ARM64_ZSTD_PACKAGES_DIR:-} ]]; then
		cp "$HAIKU_ARM64_ZSTD_PACKAGES_DIR"/zstd-[0-9]*-arm64.hpkg "$WORK/packages/"
	fi
	# libpng (above) as HAIKU_ARM64_LIBPNG_PACKAGES_DIR: Haiku's libpng build
	# feature (the PNG translator) and the libpng16 package in the image.
	for name in libpng16 libpng16_devel; do
		file=$(ls "$pool/$name"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $file ]] || die "no $name package in $pool (deps/recipes/libpng.sh)"
		cp "$file" "$WORK/libpng/"
	done
	# The picture libraries (above) as HAIKU_ARM64_IMAGE_LIBRARIES_DIR, for a
	# tree whose BuildFeatures takes them: Haiku's jpeg, libwebp, tiff,
	# jasper, libavif and libicns build features (the translators), and every
	# base package in the image (dav1d, libaom and openjpeg for libavif and
	# libicns).
	if grep -qF HAIKU_ARM64_IMAGE_LIBRARIES_DIR "$HAIKU_SOURCE/build/jam/BuildFeatures"; then
		for name in $ARM64_IMAGE_LIBRARY_PACKAGES; do
			for package in "$name" "${name}_devel"; do
				file=$(ls "$pool/$package"-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
				[[ -n $file ]] || die "no $package package in $pool (deps/recipes: $IMAGE_LIBRARIES)"
				cp "$file" "$WORK/imagelibs/"
				[[ $package == *_devel ]] || cp "$file" "$WORK/packages/"
			done
		done
	fi
	# FFmpeg as HAIKU_ARM64_FFMPEG_PACKAGES_DIR: Haiku's ffmpeg build feature,
	# for MediaConverter (rock5_ffmpeg itself goes in with the pool's rock5_*
	# packages; its devel package is kept apart, deps/recipes/rock5_ffmpeg.sh).
	base=$(ls "$pool"/rock5_ffmpeg-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
	devel=$(ls "$AIROS_ROOT"/image-inputs/arm64/ffmpeg-devel/rock5_ffmpeg_devel-[0-9]*-arm64.hpkg \
		2>/dev/null | head -n 1 || true)
	if [[ -n $base && -n $devel ]]; then
		cp "$base" "$devel" "$WORK/ffmpeg/"
	else
		echo "warning: no rock5_ffmpeg_devel (deps/build-deps.sh arm64 rock5_ffmpeg): no MediaConverter" >&2
	fi
fi
if [[ $TARGET == cubie ]]; then
	build_stage "Cubie inputs" "PowerVR graphics, firmware and U-Boot"
	# Byte-order collation: the tree's tools/cubie-a7s/mesa/build.sh checks
	# symbols with sort -u | comm, which en_US.UTF-8 collation (the
	# dashboard's builds inherit it; the runners' do not) makes comm reject
	# as unsorted, stopping the build.
	LC_COLLATE=C.UTF-8 "$AIROS_CI/deps/build-cubie.sh"
fi
# arm64 EFI: the Dragon Q8B's GPU user land (deps/build-dragon.sh), once the
# tree has its build
dragon=
if [[ $TARGET == arm64 && -x $HAIKU_SOURCE/tools/dragon-q8b/mesa/build.sh ]]; then
	build_stage "Dragon inputs" "Turnip, zink and the Adreno firmware"
	"$AIROS_CI/deps/build-dragon.sh"
	dragon=1
fi
# GL stack, EGL vendor files, demos, firmware and add-ons staged by the deps
# builds.
gl=$AIROS_ROOT/image-inputs/$TARGET
# The Mac's image takes the arm64 image's user land (libglvnd, the Mesa
# library that draws in software, the demos, Terminal's renderer), and none
# of the other machines' GPU firmware.
[[ $TARGET != apple ]] || gl=$AIROS_ROOT/image-inputs/arm64
[[ -d $gl/lib ]] && cp -a "$gl/lib/." "$WORK/libs/"
[[ -d $gl/egl ]] && cp -a "$gl/egl/." "$WORK/egl/"
[[ -d $gl/demos ]] && cp -a "$gl/demos/." "$WORK/demos/"
[[ -d $gl/apps ]] && cp -a "$gl/apps/." "$WORK/apps/"
[[ $TARGET == apple || ! -d $gl/firmware ]] || cp -a "$gl/firmware/." "$WORK/firmware/"
# arm64: Terminal's OpenGL renderer, built with the GL stack
[[ -d $gl/add-ons ]] && cp -a "$gl/add-ons/." "$WORK/add-ons/"
# x86_64: nvidia_rm, its accelerant, NVDEC and NVENC (deps/build-nvidia.sh), NVK
# (deps/build-nvk.sh), the Zink renderer (deps/build-zink.sh), libvpx
# (deps/build-libvpx.sh): each a tree with lib/ and add-ons/
for part in "$gl"/nvidia "$gl"/nvk "$gl"/zink "$gl"/libvpx; do
	[[ -d $part/lib ]] && cp -a "$part/lib/." "$WORK/libs/"
	[[ -d $part/add-ons ]] && cp -a "$part/add-ons/." "$WORK/add-ons/"
done
# arm64: the Dragon's user land for system/non-packaged/adreno, which the boot
# script links into place only where the adreno driver publishes the GPU
[[ -z $dragon ]] || cp -a "$gl/adreno" "$WORK/adreno"
# arm64: Apple M1's asahi EGL vendor and Vulkan driver (deps/build-gl.sh),
# for the Mac's image (@apple-airos), which needs it; the arm64 ISO does not
# carry it (yet).
if [[ $TARGET == apple ]]; then
	[[ -d $gl/apple-agx ]] || die "no M1 GPU user land in $gl/apple-agx (deps/build-gl.sh)"
	cp -a "$gl/apple-agx" "$WORK/apple-agx"
fi
# x86_64: amdgpu_drm and amdgpu_firmwares (and nouveau_drm, amdxdna where
# the linux-drm pin packages them), and the GPU user land of amdgpu_drm and
# nouveau_drm for system/non-packaged/amdgpu (deps/build-amdgpu.sh), which
# every x86_64 image carries
if [[ $ARCH == x86_64 ]]; then
	for name in amdgpu_drm amdgpu_firmwares; do
		ls "$gl/amdgpu/packages/$name"-[0-9]*.hpkg > /dev/null 2>&1 \
			|| die "no $name package in $gl/amdgpu/packages (deps/build-amdgpu.sh)"
	done
	cp "$gl"/amdgpu/packages/*.hpkg "$WORK/packages/"
	for file in lib/libEGL_mesa.so.0 lib/libvulkan_radeon.so lib/wayland-server-inproc.so \
			lib/libwayland-client.so.0 \
			lib/libvulkan_nouveau_drm.so lib/dri/nouveau_drv_video.so \
			add-ons/media/plugins/amduvd; do
		[[ -e $gl/amdgpu/userland/$file ]] \
			|| die "no $file in $gl/amdgpu/userland (deps/build-amdgpu.sh)"
	done
	cp -a "$gl/amdgpu/userland" "$WORK/amdgpu"
	# Pair the server with the client that signals disconnect before freeing
	# the display. Both take precedence over HaikuPorts on every GPU (#288).
	cp "$gl/amdgpu/userland/lib/"{wayland-server-inproc.so,libwayland-client.so.0} "$WORK/libs/"
	# Qt (deps/build-qt-airos.sh): the patched qt6_base goes in as a file, so
	# Qt programs installed later (Telegram from HaikuDepot) use it; of what it
	# needs, jam installs the packages its HaikuPorts list has
	# (AIROS_CI_SYSTEM_PACKAGES, with their dependencies), the others go in as
	# files too.
	qt=$AIROS_ROOT/qt/x86_64/packages
	ls "$qt"/qt6_base-[0-9]*.hpkg > /dev/null 2>&1 \
		|| die "no qt6_base package in $qt (deps/build-qt-airos.sh)"
	jamlist=$HAIKU_SOURCE/build/jam/repositories/HaikuPorts/$ARCH
	for file in "$qt"/*.hpkg; do
		name=$(basename "$file")
		name=${name%%-[0-9]*}
		if [[ $name != qt6_base ]] && grep -qE "^[[:space:]]*$name-[0-9]" "$jamlist"; then
			system_packages+=("$name")
		else
			cp "$file" "$WORK/packages/"
		fi
	done
	# What the packages above require that none of them provides, from
	# HaikuPorts (haikuports.py skips what the base has): summit_webkit
	# links libxslt, woff2 and libexecinfo from the system, mupdf needs GLib,
	# Aurora needs cmd:node, which is nodejs22, the version its runtime is
	# tested with. As for Qt, jam installs the packages its HaikuPorts list
	# has (with their dependencies); the others go in as files.
	requires=$(python3 - "$TOOLS/package/package" "$WORK/packages" "$AIROS_CI/deps" <<'PY'
import glob, os, re, subprocess, sys
tool, directory, deps = sys.argv[1:4]
sys.path.insert(0, deps)
from haikuports import satisfies
provides, requires = [], []
for f in sorted(glob.glob(os.path.join(directory, "*.hpkg"))):
    out = subprocess.run([tool, "list", "-i", f], check=True, stdout=subprocess.PIPE, text=True).stdout
    provides += re.findall(r"(?m)^\s*provides:\s*(.*)$", out)
    requires += re.findall(r"(?m)^\s*requires:\s*(.*)$", out)
print("\n".join(sorted({r for r in requires if not any(satisfies(p, r) for p in provides)})))
PY
)
	# Include gcc_syslibs in the strict pin comparison below. The SDK resolver
	# otherwise accepts 6.0.32 for llvm21_libs' libstdc++ >= 6.0.34 (#277).
	# What is in $WORK/packages already is not fetched again as a dependency:
	# HaikuPorts' qt6_base came in for qt6_declarative next to the patched one,
	# and the image had both (airos-works/haiku#46).
	files=$(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
		"$AIROS_CI/deps/haikuports.py" fetch --have "$WORK/packages" x86_64 nodejs22 gcc_syslibs $requires) \
		|| die "HaikuPorts cannot provide what the image's packages require"
	# Architecture-neutral packages that the build system's list names under
	# the architecture (file_data, which file and with it python3.12 need: jam
	# would download a file name the repository does not have), and every
	# package that needs one, go in as files.
	as_files=$(python3 - "$TOOLS/package/package" "$jamlist" $files <<'PY'
import os, re, subprocess, sys
tool, jamlist, files = sys.argv[1], sys.argv[2], sys.argv[3:]
# the list: repository : architecture : URL : "any" packages : architecture packages : debug info
listed = (open(jamlist).read().split("\n\t:\n") + ["", "", ""])[2]
misfiled = set(re.findall(r"(?m)^\s*([a-z0-9_]+)-[0-9]", listed))
info = {}
for f in files:
    out = subprocess.run([tool, "list", "-i", f], check=True, stdout=subprocess.PIPE, text=True).stdout
    word = lambda kind: {re.split(r"[\s<>=!]", v.strip())[0] for v in re.findall(rf"(?m)^\s*{kind}:\s*(.*)$", out)}
    info[f] = (word("provides"), word("requires"))
chosen = {f for f in files if f.endswith("-any.hpkg")
          and re.sub(r"-[0-9].*", "", os.path.basename(f)) in misfiled}
while True:
    provided = set().union(*(info[f][0] for f in chosen)) if chosen else set()
    more = {f for f in files if f not in chosen and info[f][1] & provided}
    if not more:
        break
    chosen |= more
print("\n".join(sorted(chosen)))
PY
)
	for file in $files; do
		name=$(basename "$file")
		name=${name%%-[0-9]*}
		if ! grep -qxF "$file" <<< "$as_files" && grep -qE "^[[:space:]]*$name-[0-9]" "$jamlist"; then
			system_packages+=("$name")
		elif [[ ! -e $WORK/packages/$(basename "$file") ]]; then
			cp "$file" "$WORK/packages/"
		fi
	done
	# and no package goes in twice under two versions
	dupes=$(for file in "$WORK"/packages/*.hpkg; do
		name=$(basename "$file"); echo "${name%%-[0-9]*}"; done | sort | uniq -d)
	[[ -z $dupes ]] || die "two versions of a package in the image:" $dupes
	# The build system's list pins older builds than HaikuPorts has now. Where
	# a package here requires more than the pinned build provides (HaikuPorts'
	# python3.12, for pgAdmin 4: lib:libexpat>=1.12.5, the pin's expat has
	# 1.12.2), the image takes HaikuPorts' current build instead, as a package
	# in place of the repository's (as CI's curl), so that package_daemon does
	# not deactivate the program at boot. The pins are the files jam
	# downloaded into the build directory; a package without one stays.
	replace=$(python3 - "$TOOLS/package/package" "$BUILD/download" "$WORK/packages" "$AIROS_CI/deps" \
			"${system_packages[*]}" $files <<'PY'
import glob, os, re, subprocess, sys
tool, download, work, deps, jam = sys.argv[1:6]
files = sys.argv[6:]
sys.path.insert(0, deps)
from haikuports import satisfies
def attrs(f, kind):
    out = subprocess.run([tool, "list", "-i", f], check=True, stdout=subprocess.PIPE, text=True).stdout
    return re.findall(rf"(?m)^\s*{kind}:\s*(.*)$", out)
requires = set()
for f in glob.glob(os.path.join(work, "*.hpkg")):
    requires.update(attrs(f, "requires"))
for f in files:
    name = re.sub(r"-[0-9].*", "", os.path.basename(f))
    if name not in jam.split():
        continue
    pins = [p for p in glob.glob(os.path.join(download, name + "-*.hpkg"))
            if re.sub(r"-[0-9].*", "", os.path.basename(p)) == name]
    if not pins:
        continue
    # strictly: an older build of the same compatible line does not do
    pinned = [re.sub(r"\s*\(compatible.*\)", "", p) for p in attrs(pins[0], "provides")]
    current = attrs(f, "provides")
    if any(any(satisfies(p, r) for p in current) and not any(satisfies(p, r) for p in pinned)
            for r in requires):
        print(f)
PY
)
	for file in $replace; do
		name=$(basename "$file")
		name=${name%%-[0-9]*}
		cp "$file" "$WORK/packages/"
		for i in "${!system_packages[@]}"; do
			[[ ${system_packages[$i]} != "$name" ]] || unset 'system_packages[$i]'
		done
		replaced+=("$(basename "$file")")
		if [[ $name == gcc_syslibs ]]; then
			# The installer's optional GCC requires exactly its own
			# gcc_syslibs version. GCC 15 also needs libmpfr >= 6.2.2.
			# Keep both out of the live system and SDK (#277).
			compiler=$(AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK \
				"$AIROS_CI/deps/haikuports.py" fetch --no-deps x86_64 gcc mpfr) \
				|| die "cannot get the optional compiler for $file"
			mkdir -p "$WORK/optional"
			for package in $compiler; do
				cp "$package" "$WORK/optional/"
				optional+=("$(basename "$package")")
			done
		fi
	done
	[[ -z $replace ]] || echo "HaikuPorts packages newer than the build system's: ${replaced[*]}"
	echo "HaikuPorts packages jam installs: ${system_packages[*]}"
	compgen -G "$WORK/packages/nodejs22-[0-9]*-x86_64.hpkg" > /dev/null \
		|| die "no nodejs22 package for Aurora"
fi
rpi_firmware=$gl/rpi-firmware
ls -1 "$WORK/packages" "$WORK/fonts" "$WORK/freetype" "$WORK/libpng" "$WORK/mupdf"

# The release: its id is the image directory's name, and a tree that knows
# System Updater (docs/airos/SYSTEM-UPDATER.md) makes the image a release it
# can update: the airos_release package names it, and the files CI puts
# outside packages go into the airos_payload package, linked from
# system/non-packaged (images/release-inputs.py). Each file of CI's trees is
# then named to jam, as AIROS_CI_FILES.
stamp=$(date -u +%Y%m%d-%H%M)-$HAIKU_REVISION
release=
# arm64: GLTeapot and GLInfo where x86_64's haiku package has them, in
# system/demos (with its Deskbar Demos entry) and system/apps, from the payload
# package of a release, so that System Updater brings them with each release;
# a tree that does not know AIROS_CI_SYSTEM_DEMOS gets both in
# system/non-packaged/demos as before.
# (apple is no release: its demos stay outside packages)
system_gl=
nonpackaged_demos=$WORK/demos
if [[ $TARGET != apple ]] \
		&& grep -q "^rule AirosMoveToPayload" "$HAIKU_SOURCE/tools/airos/ci/UserBuildConfig" \
		&& grep -q "AIROS_CI_SYSTEM_DEMOS" "$HAIKU_SOURCE/tools/airos/ci/UserBuildConfig"; then
	system_gl=1
	nonpackaged_demos=$WORK/no-nonpackaged-demos
else
	cp -a "$WORK/apps/." "$WORK/demos/"
fi
# (riscv64 and apple are no releases: nothing is published for System
# Updater to read)
if [[ $TARGET != riscv64 && $TARGET != apple ]] \
		&& grep -q "^rule AirosMoveToPayload" "$HAIKU_SOURCE/tools/airos/ci/UserBuildConfig"; then
	release=$WORK/release-inputs
	# arm64: the airos_release package moves an older install's HaikuPorts
	# entry to the repository air/OS serves (images/package-repo.py,
	# airos-works/haiku#118), where the Haiku tree has the script
	post_install=()
	if [[ $ARCH == arm64 && -f $HAIKU_SOURCE/tools/airos/ci/post-install/airos_haikuports_arm64.sh ]]; then
		post_install=(--post-install boot/post-install/airos_haikuports_arm64.sh)
	fi
	python3 "$AIROS_CI/images/release-inputs.py" "$release" --id "$stamp" \
		--target "$TARGET" --arch "$ARCH" \
		--feed "${AIROS_UPDATE_FEED:-https://github.com/airos-works/haiku/releases/download/updates-$TARGET/}" \
		--haiku-revision "$HAIKU_REVISION" --haiku-commit "$HAIKU_SHA" \
		--recipe-commit "$(git -C "$AIROS_CI" rev-parse HEAD 2>/dev/null || echo unknown)" \
		--tree "system non-packaged lib=$WORK/libs" \
		--tree "system non-packaged add-ons opengl egl_vendor.d=$WORK/egl" \
		--tree "system non-packaged demos=$nonpackaged_demos" \
		--tree "system non-packaged add-ons=$WORK/add-ons" \
		--tree "system non-packaged data firmware=$WORK/firmware" \
		--tree "system non-packaged amdgpu=$WORK/amdgpu" \
		--tree "system non-packaged adreno=$WORK/adreno" \
		"${post_install[@]}"
fi

# 3. + 4. The image.
mkdir -p "$BUILD"
cd "$BUILD"
if [[ $TARGET == rpi4 || $TARGET == cubie ]] && { [[ ! -f build/BuildConfig ]] \
		|| ! grep -q "^#c $HAIKU_SOURCE/configure" build/BuildConfig; }; then
	"$HAIKU_SOURCE/configure" --distro-compatibility compatible --no-full-xattr \
		--cross-tools-prefix "$CROSS"
fi
# The Pi's code is tuned for its Cortex-A72 (SetCPUProfile in
# tools/airos/ci/UserBuildConfig, build/jam/ArchitectureRules). Objects keep
# the flags they were compiled with, and jam does not build them again when
# the flags change: a changed profile or OPTIM builds the Pi's objects anew.
if [[ $TARGET == rpi4 ]]; then
	flags=$( { sed -n '/^rule SetCPUProfile/,/^}/p' "$HAIKU_SOURCE/build/jam/ArchitectureRules"
		grep -E 'SetCPUProfile|OPTIM' "$HAIKU_SOURCE/tools/airos/ci/UserBuildConfig" || true
	} | sha256sum | cut -c1-16)
	if [[ -d objects && $(cat cpu-profile.key 2>/dev/null) != "$flags" ]]; then
		note "code generation flags changed: the $TARGET objects are built again"
		rm -rf objects
	fi
	echo "$flags" > cpu-profile.key
fi
[[ -f $HAIKU_SOURCE/tools/airos/ci/UserBuildConfig ]] \
	|| die "$REF has no tools/airos/ci/UserBuildConfig"
# (a tree from before the product image ignores APPLE_PRODUCT_IMAGE and would
# build a lab image)
[[ $TARGET != apple ]] || grep -q APPLE_PRODUCT_IMAGE "$HAIKU_SOURCE/tools/apple-silicon/UserBuildConfig" 2>/dev/null \
	|| die "$REF cannot build a product Apple image (tools/apple-silicon/UserBuildConfig)"
{
	echo "# written by airos-ci images/build-image.sh"
	echo "AIROS_CI_PACKAGES = $WORK/packages ;"
	[[ -z $(ls "$WORK/fonts") ]] || echo "AIROS_CI_FONTS = $WORK/fonts ;"
	[[ -z $(ls "$WORK/freetype") ]] || echo "HAIKU_ARM64_FREETYPE_PACKAGES_DIR = $WORK/freetype ;"
	[[ -z $(ls "$WORK/libpng") ]] || echo "HAIKU_ARM64_LIBPNG_PACKAGES_DIR = $WORK/libpng ;"
	[[ -z $(ls "$WORK/imagelibs") ]] || echo "HAIKU_ARM64_IMAGE_LIBRARIES_DIR = $WORK/imagelibs ;"
	# arm64: libbnetapi's HTTPS from CI's OpenSSL (Haiku's BuildFeatures)
	if [[ $ARCH == arm64 ]] && grep -qF HAIKU_ARM64_OPENSSL_PACKAGE "$HAIKU_SOURCE/build/jam/BuildFeatures"; then
		openssl=$(ls "$WORK/packages"/airos_openssl-[0-9]*-arm64.hpkg 2>/dev/null | head -n 1 || true)
		[[ -n $openssl ]] || die "no airos_openssl package for arm64 (deps/recipes/openssl.sh)"
		echo "HAIKU_ARM64_OPENSSL_PACKAGE = $openssl ;"
	fi
	[[ -z $(ls "$WORK/ffmpeg") ]] || echo "HAIKU_ARM64_FFMPEG_PACKAGES_DIR = $WORK/ffmpeg ;"
	[[ -z $(ls "$WORK/mupdf") ]] || echo "HAIKU_MUPDF_PACKAGES_DIR = $WORK/mupdf ;"
	[[ -z $(ls "$WORK/libs") ]] || echo "AIROS_CI_LIBS = $WORK/libs ;"
	[[ -z $(ls "$WORK/egl") ]] || echo "AIROS_CI_EGL = $WORK/egl ;"
	if [[ -n $system_gl ]]; then
		[[ -z $(ls "$WORK/demos") ]] || echo "AIROS_CI_SYSTEM_DEMOS = $WORK/demos ;"
		[[ -z $(ls "$WORK/apps") ]] || echo "AIROS_CI_SYSTEM_APPS = $WORK/apps ;"
	else
		[[ -z $(ls "$WORK/demos") ]] || echo "AIROS_CI_DEMOS = $WORK/demos ;"
	fi
	[[ -z $(ls "$WORK/firmware") ]] || echo "AIROS_CI_FIRMWARE = $WORK/firmware ;"
	[[ -z $(ls "$WORK/add-ons") ]] || echo "AIROS_CI_ADDONS = $WORK/add-ons ;"
	[[ ! -d $WORK/amdgpu ]] || echo "AIROS_CI_AMDGPU = $WORK/amdgpu ;"
	[[ ! -d $WORK/adreno ]] || echo "AIROS_CI_ADRENO = $WORK/adreno ;"
	[[ ! -d $WORK/apple-agx ]] || echo "AIROS_CI_APPLE_AGX = $WORK/apple-agx ;"
	if [[ -n $release ]]; then
		echo "AIROS_CI_FILES = $release/files.jam ;"
		echo "AIROS_CI_RELEASE_VERSION = $(json "$release/release" 'd["version"]') ;"
		echo "AIROS_CI_RELEASE_DIR = $release ;"
	fi
	# one per line: jam refuses long lines
	if [[ ${#system_packages[@]} -gt 0 ]]; then
		echo "AIROS_CI_SYSTEM_PACKAGES ="
		printf '\t%s\n' "${system_packages[@]}" | sort -u
		echo ";"
	fi
	# arm64: FluidLite for the MIDI kit (deps/recipes/fluidlite.sh)
	deps=$AIROS_ROOT/deps/$ARCH/boot/system
	[[ $ARCH != arm64 || ! -f $deps/develop/lib/libfluidlite.a ]] || echo "AIROS_CI_FLUIDLITE = $deps ;"
	[[ $TARGET != rpi4 ]] || echo "HAIKU_RPI_FIRMWARE_DIR = $rpi_firmware ;"
	# x86_64: HaikuPorts' newer builds in place of the list's (above), before
	# the tree's UserBuildConfig: its AddHaikuImageSystemPackages (sqlite)
	# adds the list's build at once, and a later suppression put both builds
	# in the image ("would need to uninstall package sqlite-3.50.4.0-1")
	for file in "${replaced[@]}"; do
		echo "SuppressHaikuImagePackages ${file%%-[0-9]*} ;"
		echo "AIROS_CI_BASE_PACKAGES += $file ;"
	done
	for file in "${optional[@]}"; do
		echo "SuppressHaikuImagePackages ${file%%-[0-9]*} ;"
		echo "SEARCH on <airos-optional>$file = $WORK/optional ;"
		echo "AddPackageFilesToHaikuImage _packages_ : <airos-optional>$file ;"
	done
	if [[ $TARGET == apple ]]; then
		# The Mac's image definition includes the CI one itself. A product
		# image: any lab setting stops the build; the image keeps the
		# published name.
		echo "APPLE_PRODUCT_IMAGE = 1 ;"
		echo "APPLE_IMAGE_NAME = $IMAGE ;"
		echo "include $HAIKU_SOURCE/tools/apple-silicon/UserBuildConfig ;"
	else
		echo "include $HAIKU_SOURCE/tools/airos/ci/UserBuildConfig ;"
	fi
} > UserBuildConfig
rm -f "$BUILD/$IMAGE"
# The build's attribute emulation (libroot_build) keeps a symlink's attributes
# under attributes/symlink-<inode>, and nothing removes them when the link is
# deleted. $WORK is made anew for every image, so a staged symlink that gets
# the inode of an old one inherits its attributes - "Error getting info for
# attribute BEOS:TYPE" when the image copies the add-ons. Links staged here
# have no attributes of their own.
if [[ -d $BUILD/attributes ]]; then
	find "$WORK" -type l -printf '%i\n' | while read -r inode; do
		rm -rf "$BUILD/attributes/symlink-$inode"
	done
fi
# The Pi's and the Cubie's own build directories (build-sdk.sh prunes the
# architecture's; lib/env.sh)
[[ $BUILD == "$HAIKU_BUILD" ]] || prune_attributes "$BUILD"
note "jam @$PROFILE $JAM_TARGET"
build_stage "image" "jam @$PROFILE $JAM_TARGET"
jam -q -j"$JOBS" "@$PROFILE" $JAM_TARGET
if [[ $TARGET == apple ]]; then
	# the loader a Mac's EFI system partition gets (EFI/BOOT/BOOTAA64.EFI)
	jam -q -j"$JOBS" haiku_loader.efi
fi
if [[ $TARGET == cubie ]]; then
	jam -q -j"$JOBS" '<build>fat_shell' haiku_loader.efi
	CUBIE_BUILD=$BUILD CUBIE_BOOTLOADER_DIR=$gl/boot UBOOT_BIN=$gl/boot/u-boot.bin \
		"$HAIKU_SOURCE/tools/cubie-a7s/build-sd-image.sh" \
		"$BUILD/haiku-airos-cubie.image" "$BUILD/$IMAGE"
fi
if [[ $TARGET == riscv64 ]]; then
	# The boot chain of the ClockworkPi R-01 (U-Boot's SPL, OpenSBI and U-Boot
	# with UEFI, for the Allwinner D1) ahead of the first partition of the
	# image jam made: the tree's tools/riscv64, with the pinned host tools of
	# sdk/build-riscv64-host.sh.
	build_stage "image" "the ClockworkPi R-01's boot chain"
	"$AIROS_CI/sdk/build-riscv64-host.sh"
	. "$AIROS_TOOLCHAIN/riscv64-host/env.sh"
	UBOOT_SRC=$AIROS_SRC/u-boot-d1 UBOOT_BUILD=$AIROS_BUILD/u-boot-d1 \
		"$HAIKU_SOURCE/tools/riscv64/d1/build-u-boot.sh" "$WORK/u-boot-sunxi-with-spl.bin"
	"$HAIKU_SOURCE/tools/riscv64/build-sd-image.sh" \
		"$BUILD/haiku-airos-riscv64.mmc" "$BUILD/$IMAGE" "$WORK/u-boot-sunxi-with-spl.bin"
	# What the boot chain was built from, for the manifest
	mkdir -p "$gl"
	{
		echo "u_boot $(git -C "$AIROS_SRC/u-boot-d1" rev-parse HEAD) (smaeul/u-boot d1-wip," \
			"with the tree's tools/riscv64/d1)"
		echo "opensbi $(json "$AIROS_CI/sdk/riscv64-host.lock.json" \
			'[p["version"] for p in d if p["package"] == "opensbi"][0]') (Ubuntu's opensbi package)"
		echo "host_tools $(cat "$AIROS_TOOLCHAIN/riscv64-host/key")"
		echo "sha256 $(sha256sum "$WORK/u-boot-sunxi-with-spl.bin" | cut -d' ' -f1)"
	} > "$gl/bootchain-sources.txt"
fi
[[ -f $BUILD/$IMAGE ]] || die "build made no $IMAGE"
# The regression tests the smoke test runs inside the image (the tree's
# tools/airos/ci/guest-tests: one jam target per line; images/guest-tests.py).
# The Pi's image is not booted in QEMU; riscv64's is, without them so far.
guest_tests=()
if [[ $TARGET != rpi4 && $TARGET != riscv64 && -f $HAIKU_SOURCE/tools/airos/ci/guest-tests ]]; then
	mapfile -t guest_tests < <(sed -e 's/#.*//' "$HAIKU_SOURCE/tools/airos/ci/guest-tests" \
		| awk 'NF { print $1 }')
fi
if [[ ${#guest_tests[@]} -gt 0 ]]; then
	note "guest tests: ${guest_tests[*]}"
	build_stage "image" "guest tests: ${guest_tests[*]}"
	jam -q -j"$JOBS" "${guest_tests[@]}"
fi
# The debug kernel (DEBUG_KERNEL=1; by default for the nightly, scheduled
# runs): the haiku package once more, from the same tree and UserBuildConfig
# with the kernel's debug checks at level 2, in a build directory of its own
# (jam does not build objects again when only their flags change). Every
# kernel-mode object of the package is built for it (Haiku's level marker).
# smoke-test.sh boots the image with it in place of the image's own
# (debug-kernel/haiku.hpkg next to the image): lock and interrupt-state
# assertions, and new kernel memory filled with 0xcc (QEMU's starts out zero).
# x86_64 only so far: arm64's (QEMU without KVM, slower again at level 2) is
# still to be tried. Scheduled and manually started runs build it. A build
# that fails is reported (debug-kernel/build-failed.txt, which the smoke test
# names) but does not stop the image.
case ${GITHUB_EVENT_NAME:-} in
	schedule|workflow_dispatch) DEBUG_KERNEL=${DEBUG_KERNEL:-1} ;;
	*) DEBUG_KERNEL=${DEBUG_KERNEL:-0} ;;
esac
debug_package= debug_failed=
if [[ $DEBUG_KERNEL == 1 && $TARGET == x86_64 ]]; then
	DEBUG_BUILD=$AIROS_BUILD/haiku-$TARGET-kdebug2
	note "debug kernel: haiku.hpkg at KDEBUG_LEVEL 2 ($DEBUG_BUILD)"
	build_stage "image" "debug kernel: the haiku package at KDEBUG_LEVEL 2"
	mkdir -p "$DEBUG_BUILD"
	# (an if condition: set -e is off in there, so each step checks itself)
	if ! (
		cd "$DEBUG_BUILD" || exit 1
		if ! grep -q "^#c $HAIKU_SOURCE/configure" build/BuildConfig 2>/dev/null \
				|| ! grep -qF -- "--cross-tools-prefix $CROSS" build/BuildConfig; then
			"$HAIKU_SOURCE/configure" --distro-compatibility compatible --no-full-xattr \
				--cross-tools-prefix "$CROSS" || exit 1
		fi
		# HaikuPorts' build packages, as the main build has them
		[[ -e download || ! -d $BUILD/download ]] || cp -al "$BUILD/download" download
		{
			cat "$BUILD/UserBuildConfig"
			echo "TARGET_KERNEL_DEFINES += KDEBUG_LEVEL=2 ;"
		} > UserBuildConfig || exit 1
		zstd_build_feature "$ARCH" "$DEBUG_BUILD" "$HAIKU_SOURCE"
		if [[ -d attributes ]]; then
			find "$WORK" -type l -printf '%i\n' | while read -r inode; do
				rm -rf "attributes/symlink-$inode"
			done
		fi
		prune_attributes "$DEBUG_BUILD"
		rm -f objects/haiku/$ARCH/packaging/packages/haiku.hpkg
		jam -q -j"$JOBS" "@$PROFILE" haiku.hpkg 2>&1 | tee jam.log
		[[ ${PIPESTATUS[0]} == 0 ]]
	) || [[ ! -f $DEBUG_BUILD/objects/haiku/$ARCH/packaging/packages/haiku.hpkg ]]; then
		debug_failed=1
		echo "warning: the debug kernel build failed; the image goes on without it"
	else
		debug_package=$DEBUG_BUILD/objects/haiku/$ARCH/packaging/packages/haiku.hpkg
	fi
	rm -f "$DEBUG_BUILD/UserBuildConfig"
fi
# The SDK's build directory must not keep this UserBuildConfig.
[[ $TARGET == rpi4 || $TARGET == cubie ]] || rm -f "$BUILD/UserBuildConfig"

# 5. Publish.
note "publish"
build_stage "publish" "xz, checksums, manifest"
dest=$AIROS_ARTIFACTS/images/$TARGET/$stamp
public=$dest
if [[ $TARGET == x86_64 ]]; then
	# Keep the ISO and updater packages outside the HTTP tree until the
	# BIOS and UEFI installer checks have all passed.
	dest=$AIROS_DATA/pending-images/$TARGET/$stamp
	[[ ! -e $public ]] || die "image already published: $public"
	mkdir -p "${public%/*}" "${dest%/*}"
	find "${dest%/*}" -mindepth 1 -maxdepth 1 -type d -name '2*' -mtime +1 -exec rm -rf {} +
fi
mkdir -p "$dest"
size=$(stat -c %s "$BUILD/$IMAGE")
# The x86_64 ISO exceeds GitHub's 2 GiB asset limit at preset 6. Preset 9
# fits the same ISO in one download. Limit its more memory-intensive workers.
xz_options=(-T0 -6)
if [[ $TARGET == x86_64 ]]; then
	xz_options=(-T8 -9)
fi
xz "${xz_options[@]}" -c "$BUILD/$IMAGE" > "$dest/$IMAGE.xz"
for test in "${guest_tests[@]}"; do
	# SimpleTest follows its Jamfile. MobilePlayground's visual test is
	# built beside the application in release/apps/playground.
	program=$(find "$BUILD/objects/haiku/$ARCH/release"/{tests,apps} \
		-type f -name "$test" -print -quit)
	[[ -n $program ]] || die "guest test $test was not built"
	mkdir -p "$dest/guest-tests"
	cp "$program" "$dest/guest-tests/"
done
if [[ -n $debug_package ]]; then
	mkdir -p "$dest/debug-kernel"
	cp "$debug_package" "$dest/debug-kernel/haiku.hpkg"
elif [[ -n $debug_failed ]]; then
	mkdir -p "$dest/debug-kernel"
	tail -n 60 "$DEBUG_BUILD/jam.log" > "$dest/debug-kernel/build-failed.txt" 2>/dev/null \
		|| echo "no jam log" > "$dest/debug-kernel/build-failed.txt"
fi
( cd "$dest" && sha256sum "$IMAGE.xz" > "$IMAGE.xz.sha256" )
if [[ $TARGET == apple ]]; then
	loader=$(find "$BUILD/objects/haiku/arm64" -name haiku_loader.efi -path '*/release/*' \
		| head -n 1)
	[[ -n $loader ]] || die "no haiku_loader.efi in $BUILD"
	cp "$loader" "$dest/airos-apple-loader.efi"
	( cd "$dest" && sha256sum airos-apple-loader.efi > airos-apple-loader.efi.sha256 )
fi
image_sha=$(sha256sum "$BUILD/$IMAGE" | cut -d' ' -f1)
# The airos-ci revision that made the image: its fork pins, Office and Media
# pins and recipes; "modified" when the checkout had uncommitted changes.
AIROS_CI_COMMIT=$(git -C "$AIROS_CI" rev-parse HEAD 2>/dev/null || echo unknown) \
AIROS_CI_MODIFIED=$(git -C "$AIROS_CI" status --porcelain --untracked-files=no 2>/dev/null | head -c1) \
AIROS_FORKS_LOCK_SHA=$(sha256sum "$AIROS_CI/forks/forks.lock.json" | cut -d' ' -f1) \
AIROS_BUILD_TOOLS_SHA=$(cat "$HAIKU_BUILD/cross-tools-$ARCH/.buildtools-revision") \
AIROS_CC_VERSION=$("${CROSS}gcc" -dumpfullversion) \
AIROS_IMAGE_RECIPE_SHA=$(sha256sum "$AIROS_CI/images/build-image.sh" | cut -d' ' -f1) \
python3 - "$dest/manifest.json" "$TARGET" "$IMAGE" "$size" "$image_sha" "$HAIKU_REVISION" \
	"$HAIKU_SHA" "$WORK/packages" "$gl" "$WORK/fonts" "$WORK/freetype" "$WORK/libpng" <<'EOF'
import glob, hashlib, json, os, sys, datetime
out, target, image, size, sha, rev, haiku_sha, pkgdir, inputs = sys.argv[1:10]
# The packages CI put in the image: AIROS_CI_PACKAGES, the fonts, FreeType and
# libpng (whose _devel packages only build Haiku).
pkgs = sorted((os.path.join(d, p) for d in [pkgdir] + sys.argv[10:] for p in os.listdir(d)
               if p.endswith(".hpkg") and "_devel-" not in p), key=os.path.basename)
# What the files outside packages were built from (the *-sources.txt the deps
# builds leave with them: GL stacks, NVIDIA, NVK, Zink).
sources = {}
for path in sorted(glob.glob(os.path.join(inputs, "*-sources.txt"))
                   + glob.glob(os.path.join(inputs, "*", "*-sources.txt"))):
    name = os.path.basename(path)[:-len("-sources.txt")]
    sources[name] = dict(line.split(" ", 1) for line in open(path).read().splitlines() if " " in line)
json.dump({
    "inputs": sources,
    # (riscv64 has none of the pinned sets)
    "office": json.load(open(os.path.join(pkgdir, "office-sources.json"))) if os.path.exists(os.path.join(pkgdir, "office-sources.json")) else None,
    "developer": json.load(open(os.path.join(pkgdir, "developer-sources.json"))) if os.path.exists(os.path.join(pkgdir, "developer-sources.json")) else None,
    "media": json.load(open(os.path.join(pkgdir, "media-sources.json"))) if os.path.exists(os.path.join(pkgdir, "media-sources.json")) else None,
    "bridge": json.load(open(os.path.join(pkgdir, "bridge-sources.json"))) if os.path.exists(os.path.join(pkgdir, "bridge-sources.json")) else None,
    "mail": json.load(open(os.path.join(pkgdir, "mail-sources.json"))) if os.path.exists(os.path.join(pkgdir, "mail-sources.json")) else None,
    "recipe": {"repository": "https://github.com/airos-works/airos-ci",
               "commit": os.environ["AIROS_CI_COMMIT"],
               "modified": bool(os.environ["AIROS_CI_MODIFIED"]),
               "forks_lock_sha256": os.environ["AIROS_FORKS_LOCK_SHA"]},
    "toolchain": {"buildtools_commit": os.environ["AIROS_BUILD_TOOLS_SHA"],
                  "gcc": os.environ["AIROS_CC_VERSION"],
                  "image_recipe_sha256": os.environ["AIROS_IMAGE_RECIPE_SHA"]},
    "target": target, "image": image, "image_bytes": int(size), "image_sha256": sha,
    "built": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "haiku": {"repository": "https://github.com/airos-works/haiku", "revision": rev, "commit": haiku_sha},
    "packages": [{"file": os.path.basename(p), "sha256": hashlib.sha256(open(p, "rb").read()).hexdigest()}
                 for p in pkgs],
}, open(out, "w"), indent=1)
EOF
# The release's packages for System Updater's feed, from the image itself
# (images/release-feed.py; published once the smoke test passed). bfs_shell
# mounts the image to read it, so only after its checksum above.
if [[ -n $release ]]; then
	build_stage "publish" "the release's packages for System Updater"
	boot_files=()
	if [[ $TARGET == rpi4 ]]; then
		boot_files+=(--boot-file "$BUILD/airos-boot.tgz")
		boot_files+=(--boot-file "$(find "$BUILD/objects/haiku/arm64" -name haiku_loader.rpi \
			-path '*/release/*' | head -n 1)=airos-loader.img")
	fi
	python3 "$AIROS_CI/images/release-feed.py" extract "$BUILD/$IMAGE" "$dest/release" \
		--tools "$BUILD/objects/linux/x86_64/release/tools" \
		--haiku-source "$HAIKU_SOURCE" "${boot_files[@]}"
fi
if [[ $TARGET == x86_64 ]]; then
	ln -sfn "$stamp" "${dest%/*}/current"
else
	ln -sfn "$stamp" "$AIROS_ARTIFACTS/images/$TARGET/latest"
	ls -1dt "$AIROS_ARTIFACTS/images/$TARGET"/2* | tail -n +6 | xargs -r rm -rf
fi
echo "image: $dest/$IMAGE.xz ($(du -h "$dest/$IMAGE.xz" | cut -f1); $((size / 1048576)) MiB uncompressed)"
{
	echo "IMAGE_DIR=$public"
	echo "SMOKE_DIR=$dest"
} >> "${GITHUB_OUTPUT:-/dev/null}"
[[ -z $BUILD_ID ]] || python3 "$AIROS_CI/lib/status.py" end "$BUILD_ID" built "image_dir=$public" \
	"haiku=$HAIKU_REVISION" "image=$IMAGE.xz" "stamp=$stamp" || true
