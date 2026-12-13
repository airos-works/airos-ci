#!/usr/bin/env bash
# build-release-sdk.sh ARCH RELEASE
#
# A cross SDK for a stock Haiku release (not air/OS), for programs that must
# run on a plain Haiku installation, such as Summit's Haiku build. Haiku has
# no arm64 release: arm64's r1beta6 is the arm64 nightly image of a pinned
# revision of Haiku's master (versioned r1~beta6_hrevN, as the release's
# packages are), and there is no HaikuPorts repository for arm64 either, so
# that SDK has only the image's packages and their devel parts.
#
#   $AIROS_SDK/ARCH-RELEASE/env.sh    as sdk/build-sdk.sh writes it (source it,
#                                     or set AIROS_SDK_NAME=ARCH-RELEASE)
#   $AIROS_SDK/ARCH-RELEASE/sysroot   boot/system of a fresh installation of
#                                     the release: every package of its image,
#                                     its haiku_devel, the private headers of
#                                     its commit, and the HaikuPorts devel
#                                     packages below, whose link names lead
#                                     to the image's own libraries
#   $AIROS_SDK/ARCH-RELEASE/packages  the packages the sysroot was made from
#                                     (haikuports.py reads their provides)
#
# Nothing comes from the air/OS fork except what does not end up in a
# binary: the cross compiler (the same GCC as the release's gcc_syslibs) and
# the host tools (package, rc, xres, mimeset, bfs_shell) of the ARCH SDK.
# The compiler, rc and xres are copied into the SDK (cross-tools/,
# host-tools/), so building against it does not wait for air/OS image
# builds, which hold the ARCH SDK's lock; packaging still uses the ARCH SDK's
# tools and attribute store under its lock.
#
# Whatever is in sysroot/boot/system/lib is on every installation of the
# release, so a program links the release's libraries rather than carrying
# its own copies (two copies of a library in one process clash: a system
# add-on loaded there gets the program's older one). Only the devel parts of
# HaikuPorts packages are added for those, whose headers may be a little
# newer than the image's libraries: linking against the image's libraries
# catches a symbol the release lacks. Scintilla and Lexilla, which the image
# lacks, are added whole; packages that link them have to require them.
#
# The image's packages come from the release's ISO (arm64: the nightly's
# image), checked against its published SHA-256, haiku_devel from the
# release's build in the Haiku repository, checked against that repository's
# checksum.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-release-sdk.sh x86_64|arm64 r1beta6}
RELEASE=${2:?usage: build-release-sdk.sh x86_64|arm64 r1beta6}
NAME=$ARCH-$RELEASE
# ARCHIVE: the download (checked against ARCHIVE_SHA256), IMAGE: the disk
# image in it (the same file for an ISO), REPO_BRANCH: the branch of the Haiku
# repository whose build VERSION has the image's haiku_devel. TARGET_NAME is
# what the programs say they are built for. HAIKUPORTS: devel packages for
# libraries the image has (the ones Summit's engine and browser use), and two
# libraries it lacks. BOOTSTRAP: devel packages of the image's bootstrap
# packages (Haiku's build-packages, which have no repository file: pinned
# here by SHA-256). gcc_syslibs_devel is added below, at the image's own
# gcc_syslibs version. COMPAT: Haiku libraries the image lacks that programs
# built for it link (Summit's engine: the Media Kit and the Game Kit), built
# from the image's own commit into $SDK/compat/lib. A program carries them
# where it looks after /boot/system/lib, so on a Haiku that has them the
# system's are used; without media_server and the decoder add-ons the media
# calls fail as they would on any system without them.
case $ARCH-$RELEASE in
	x86_64-r1beta6)
		# The image's haiku package is r1~beta6_hrev59866_79 (874f0cea9d).
		VERSION=r1~beta6_hrev59866_79
		COMMIT=874f0cea9d07c6091817acf8e2cef61f2b2c453f
		ARCHIVE=haiku-r1beta6-x86_64-anyboot.iso
		ARCHIVE_SHA256=bb7743474fd175aea511be1799764ba054465285bbdf54c4722ca61d1fb4f5c9
		ARCHIVE_URLS=(https://mirrors.rit.edu/haiku/r1beta6/$ARCHIVE
			https://ftp.osuosl.org/pub/haiku/r1beta6/$ARCHIVE
			https://mirror.aarnet.edu.au/pub/haiku/r1beta6/$ARCHIVE)
		IMAGE=$ARCHIVE
		REPO_BRANCH=r1beta6
		TARGET_NAME="Haiku R1/beta6"
		HAIKUPORTS=(zlib_devel curl_devel openssl3_devel nghttp2_devel libpsl_devel
			sqlite_devel libxml2_devel libxslt_devel libjpeg_turbo_devel libpng16_devel libwebp_devel
			lcms_devel brotli_devel woff2_devel freetype_devel expat_devel fontconfig_devel harfbuzz_devel
			libavif1.0_devel libexecinfo_devel scintilla scintilla_devel lexilla lexilla_devel)
		BOOTSTRAP=()
		COMPAT=()
		PACKAGE_COMPRESSION=
		;;
	arm64-r1beta6)
		# The arm64 nightly of hrev60523 (1 December 2026), commit f6c71a238a
		# (Haiku's git; the GitHub mirror has no hrev tags). Its image has
		# Haiku and the bootstrap packages the build takes: bash, coreutils,
		# FreeType 2.6.3, gcc_syslibs, ICU 74, ncurses, zlib, Noto; no
		# OpenSSL, curl, Fontconfig, Mesa, FFmpeg or Scintilla. Old nightly
		# images and repository builds are deleted after some months: what
		# was fetched stays in $CACHE.
		VERSION=r1~beta6_hrev60523
		COMMIT=f6c71a238af85974280d8740bc8a9cd81cb9c857
		ARCHIVE=haiku-master-hrev60523-arm64-mmc.zip
		ARCHIVE_SHA256=28b108fc22d171ffcdf15e47203e95b71f4aee92ab6efb22f2371fc42745114e
		ARCHIVE_URLS=(https://haiku-nightly.cdn.haiku-os.org/arm64/$ARCHIVE)
		IMAGE=haiku-master-hrev60523-arm64-mmc.image
		REPO_BRANCH=master
		TARGET_NAME="Haiku hrev60523"
		HAIKUPORTS=()
		BOOTSTRAP=(zlib_devel-1.2.13_bootstrap-1-arm64.hpkg:91ad453a53e07b4cad45aa545ec197eaa06e9a6a79f72c41f1b0797f6b3932bc)
		# The nightly is Haiku's minimum image: no Media Kit or Game Kit
		# (libmedia.so, libgame.so; haiku_devel has their headers only).
		COMPAT=(libmedia.so libgame.so)
		# Nor zstd: its package kit and packagefs read zlib packages only
		# ("Operation not supported" for the zstd ones air/OS's tool makes).
		PACKAGE_COMPRESSION=zlib
		;;
	*) die "no release $RELEASE for $ARCH" ;;
esac
HAIKU_REPO_URL=https://eu.hpkg.haiku-os.org/haiku/$REPO_BRANCH/$ARCH/$VERSION
BUILD_PACKAGES_URL=https://eu.hpkg.haiku-os.org/haikuports/master/build-packages/packages
UPSTREAM=${HAIKU_UPSTREAM:-https://github.com/haiku/haiku.git}

if [[ ${AIROS_LOCKED:-} != haiku-$NAME ]]; then
	exec env AIROS_LOCKED=haiku-$NAME flock "$AIROS_LOCKS/haiku-$NAME.lock" "$0" "$@"
fi
# The compiler and host tools of the air/OS SDK, read under its lock.
exec {base_lock}>"$AIROS_LOCKS/haiku-$ARCH.lock"
flock -s "$base_lock"
[[ -f $AIROS_SDK/$ARCH/env.sh ]] || die "no $ARCH SDK for the compiler and host tools; run sdk/build-sdk.sh $ARCH"
. "$AIROS_SDK/$ARCH/env.sh"
BASE_CROSS=$CROSS BASE_TOOLS=$TOOLS
[[ -x $TOOLS/bfs_shell/bfs_shell ]] || die "no bfs_shell in $TOOLS (jam '<build>bfs_shell' in $HAIKU_BUILD)"

CACHE=$AIROS_CACHE/haiku-release/$NAME
SDK=$AIROS_SDK/$NAME
mkdir -p "$CACHE"
package=$TOOLS/package/package

note "$ARCHIVE"
if [[ ! -f $CACHE/$ARCHIVE ]] || ! echo "$ARCHIVE_SHA256  $CACHE/$ARCHIVE" | sha256sum -c --status; then
	for url in "${ARCHIVE_URLS[@]}"; do
		curl -fsSL --retry 3 -o "$CACHE/$ARCHIVE.part" "$url" && mv "$CACHE/$ARCHIVE.part" "$CACHE/$ARCHIVE" && break
		echo "warning: $url failed" >&2
	done
	echo "$ARCHIVE_SHA256  $CACHE/$ARCHIVE" | sha256sum -c --status || die "$ARCHIVE does not match its SHA-256"
fi
images=$CACHE/image-packages
if [[ ! -f $images/.done ]]; then
	image=$CACHE/$IMAGE
	if [[ $IMAGE != "$ARCHIVE" ]]; then
		image=$CACHE/$IMAGE.tmp
		unzip -p "$CACHE/$ARCHIVE" "$IMAGE" > "$image" || die "$ARCHIVE has no $IMAGE"
	fi
	# The BFS partition of the image (an MBR entry: the first of the
	# anyboot ISO, the second of the arm64 image, after its EFI partition).
	read -r start size < <(python3 - "$image" <<'EOF'
import struct, sys
mbr = open(sys.argv[1], "rb").read(512)
for i in range(4):
    entry = mbr[446 + 16 * i: 462 + 16 * i]
    if entry[4] == 0xeb:  # BeOS/Haiku BFS
        lba, count = struct.unpack("<II", entry[8:16])
        print(lba * 512, count * 512)
        break
else:
    sys.exit("no BFS partition in the image")
EOF
)
	rm -rf "$images" "$CACHE/copy"
	mkdir -p "$CACHE/copy"
	printf 'cp -r /myfs/system/packages :%s/copy/\nquit\n' "$CACHE" \
		| "$TOOLS/bfs_shell/bfs_shell" --start-offset "$start" --end-offset "$((start + size))" "$image" > "$CACHE/copy.log"
	[[ $image == "$CACHE/$ARCHIVE" ]] || rm -f "$image"
	mv "$CACHE/copy/packages" "$images"
	rm -rf "$CACHE/copy"
	ls "$images"/haiku-"$VERSION"-*.hpkg > /dev/null || die "the image has no haiku $VERSION package"
	touch "$images/.done"
fi

note "haiku_devel $VERSION"
curl -fsSL --retry 3 -o "$CACHE/repo" "$HAIKU_REPO_URL/repo"
"$TOOLS/package_repo/package_repo" list -v "$CACHE/repo" > "$CACHE/repo.txt"
checksum() { # checksum NAME: the repository's SHA-256 of package NAME
	awk -v n="$1" '$1 == "name:" { cur = $2 } $1 == "checksum:" && cur == n { print $2 }' "$CACHE/repo.txt"
}
devel=haiku_devel-$VERSION-1-$ARCH.hpkg
if [[ ! -f $CACHE/$devel ]] || [[ $(sha256sum < "$CACHE/$devel" | cut -d' ' -f1) != "$(checksum haiku_devel)" ]]; then
	curl -fsSL --retry 3 -o "$CACHE/$devel" "$HAIKU_REPO_URL/packages/$devel"
fi
[[ $(sha256sum < "$CACHE/$devel" | cut -d' ' -f1) == "$(checksum haiku_devel)" ]] || die "$devel does not match the repository"
[[ $(sha256sum < "$images/haiku-$VERSION-1-$ARCH.hpkg" | cut -d' ' -f1) == "$(checksum haiku)" ]] \
	|| die "the image's haiku package is not the repository's $VERSION"

note "private headers ($COMMIT)"
src=$CACHE/haiku-headers
if [[ $(git -C "$src" rev-parse HEAD 2>/dev/null) != "$COMMIT" ]]; then
	rm -rf "$src"
	git init -q "$src"
	git -C "$src" remote add origin "$UPSTREAM"
	git -C "$src" sparse-checkout set --no-cone /headers/private/
	git -C "$src" fetch -q --depth 1 --filter=blob:none origin "$COMMIT"
	git -C "$src" checkout -q FETCH_HEAD
fi

compat_dir=$CACHE/compat
if [[ ${#COMPAT[@]} -gt 0 ]]; then
	note "the kits the image lacks: ${COMPAT[*]} ($COMMIT)"
	# The whole tree of the image's commit, configured with the SDK's
	# compiler; kept by commit and compiler, so it is built once.
	tree=$CACHE/haiku-tree build=$CACHE/haiku-build
	key=$( { echo "$COMMIT ${COMPAT[*]}"; "${BASE_CROSS}gcc" --version | head -1; } | sha256sum | cut -c1-16)
	if [[ $(cat "$compat_dir/.key" 2>/dev/null) != "$key" ]]; then
		if [[ $(git -C "$tree" rev-parse HEAD 2>/dev/null) != "$COMMIT" ]]; then
			rm -rf "$tree"
			git init -q "$tree"
			git -C "$tree" remote add origin "$UPSTREAM"
			git -C "$tree" fetch -q --depth 1 origin "$COMMIT"
			git -C "$tree" checkout -q FETCH_HEAD
		fi
		rm -rf "$build" "$compat_dir"
		mkdir -p "$build"
		(cd "$build" && "$tree/configure" --distro-compatibility compatible --no-full-xattr \
			--cross-tools-prefix "$BASE_CROSS") > "$CACHE/compat-configure.log" 2>&1 \
			|| { tail -20 "$CACHE/compat-configure.log"; die "configuring Haiku $COMMIT failed"; }
		(cd "$build" && jam -q -j"$JOBS" "${COMPAT[@]}") > "$CACHE/compat-build.log" 2>&1 \
			|| { grep -m5 -B2 -A10 -E 'error|failed' "$CACHE/compat-build.log"; die "building ${COMPAT[*]} failed (log: $CACHE/compat-build.log)"; }
		mkdir -p "$compat_dir.new"
		for lib in "${COMPAT[@]}"; do
			found=$(find "$build/objects/haiku" -name "$lib" -type f -path '*/release/*' | head -n 1)
			[[ -n $found ]] || die "the Haiku build made no $lib"
			cp "$found" "$compat_dir.new/"
		done
		echo "$key" > "$compat_dir.new/.key"
		rm -rf "$compat_dir" && mv "$compat_dir.new" "$compat_dir"
		# The objects are not needed again for this commit.
		rm -rf "$build"
	fi
	ls -l "$compat_dir"
fi

note "sysroot $NAME"
new=$SDK.new
rm -rf "$new"
root=$new/sysroot/boot/system
mkdir -p "$root" "$new/packages"
# Everything a fresh installation has, but documentation, fonts and firmware.
for file in "$images"/*.hpkg; do
	case $(basename "$file") in
		haiku_userguide*|haiku_welcome*|be_book*|*_firmwares*|*_firmware-*|noto*|timgmsoundfont*|*sounds*) continue ;;
	esac
	cp "$file" "$new/packages/"
done
cp "$CACHE/$devel" "$new/packages/"
for file in "$new"/packages/*.hpkg; do
	"$package" extract -C "$root" "$file" > /dev/null
done
rm -f "$root/.PackageInfo"
mkdir -p "$root/develop/headers"
cp -a "$src/headers/private" "$root/develop/headers/"
# libgcc_s ahead of libgcc's private unwinder copy, and GNU hash tables next to
# the SysV ones (haiku#200), for everything linked with the specs file.
printf '*libgcc:\n-lgcc_s -lgcc\n\n*link:\n+ --hash-style=both\n\n' \
	> "$new/shared-unwinder.specs"
mkdir -p "$new/compat/lib"
[[ ${#COMPAT[@]} == 0 ]] || cp "${COMPAT[@]/#/$compat_dir/}" "$new/compat/lib/"
# The compiler, and the host rc and xres with their libraries.
rsync -rl "${BASE_CROSS%/bin/*}/" "$new/cross-tools/"
mkdir -p "$new/host-tools/bin" "$new/host-tools/lib"
cp -L "$TOOLS/rc/rc" "$TOOLS/xres" "$new/host-tools/bin/"
for lib in $(ldd "$TOOLS/rc/rc" "$TOOLS/xres" | awk '$3 ~ /objects\/linux\/lib/ {print $3}' | sort -u); do
	cp -L "$lib" "$new/host-tools/lib/"
done
for tool in "$new"/host-tools/bin/*; do
	patchelf --set-rpath '$ORIGIN/../lib' "$tool"
done
note "HaikuPorts devel packages"
# Into the new sysroot, before it replaces the SDK in use: a failure here
# (a package HaikuPorts no longer has) leaves the last good SDK alone. They
# came after the replacement until 12 November 2026, and a failed fetch left
# an SDK without zlib.h that broke Summit's Haiku build.
#
# gcc_syslibs_devel at the image's gcc_syslibs version exactly: its headers
# and static libraries go with the release's GCC (13.3, the SDK's compiler),
# and HaikuPorts has moved on (GCC 15 on master and r1beta6 since November
# 2026) and deleted the old builds. Kept in $CACHE once found. arm64's is a
# bootstrap package, from Haiku's build-packages.
syslibs=$(cd "$images" && ls gcc_syslibs-[0-9]*-"$ARCH".hpkg)
gcc_devel=${syslibs/#gcc_syslibs-/gcc_syslibs_devel-}
if [[ ! -f $CACHE/$gcc_devel ]]; then
	known=$AIROS_CACHE/haikuports/$ARCH/packages/$gcc_devel
	[[ ! -f $known ]] || { cp "$known" "$CACHE/$gcc_devel.part" && mv "$CACHE/$gcc_devel.part" "$CACHE/$gcc_devel"; }
	for url in "https://eu.hpkg.haiku-os.org/haikuports/$RELEASE/$ARCH/current/packages" \
			"https://eu.hpkg.haiku-os.org/haikuports/master/$ARCH/current/packages" "$BUILD_PACKAGES_URL"; do
		[[ -f $CACHE/$gcc_devel ]] && break
		curl -fsSL --retry 3 -o "$CACHE/$gcc_devel.part" "$url/$gcc_devel" 2> /dev/null \
			&& mv "$CACHE/$gcc_devel.part" "$CACHE/$gcc_devel"
	done
	rm -f "$CACHE/$gcc_devel.part"
fi
[[ -f $CACHE/$gcc_devel ]] || die "no $gcc_devel, the devel package of the image's $syslibs (HaikuPorts has deleted it; put a copy in $CACHE)"
: > "$CACHE/haikuports.txt"
# haikuports.py reads the package tools from the air/OS SDK of ARCH (the same
# as this one's), since this one is not in place yet.
[[ ${#HAIKUPORTS[@]} == 0 ]] \
	|| "$AIROS_CI/deps/haikuports.py" fetch --no-deps "$ARCH" "${HAIKUPORTS[@]}" > "$CACHE/haikuports.txt"
for entry in "${BOOTSTRAP[@]}"; do
	file=${entry%%:*} sha=${entry#*:}
	if [[ ! -f $CACHE/$file ]] || [[ $(sha256sum < "$CACHE/$file" | cut -d' ' -f1) != "$sha" ]]; then
		curl -fsSL --retry 3 -o "$CACHE/$file.part" "$BUILD_PACKAGES_URL/$file" && mv "$CACHE/$file.part" "$CACHE/$file"
	fi
	[[ $(sha256sum < "$CACHE/$file" | cut -d' ' -f1) == "$sha" ]] || die "$file does not match its SHA-256"
	echo "$CACHE/$file" >> "$CACHE/haikuports.txt"
done
echo "$CACHE/$gcc_devel" >> "$CACHE/haikuports.txt"
while read -r file; do
	cp "$file" "$new/packages/"
	"$package" extract -C "$root" "$file" > /dev/null
done < "$CACHE/haikuports.txt"
rm -f "$root/.PackageInfo"
# Links that name /boot/system point into the sysroot; the link names of a
# devel package of a newer HaikuPorts build lead to the image's libraries.
python3 "$AIROS_CI/lib/fix-devel-links.py" "$root"
[[ -f $root/develop/headers/zlib.h ]] || die "the sysroot has no zlib.h after the devel packages"

cat > "$new/env.sh" <<EOF
# Haiku $RELEASE $ARCH cross SDK (stock Haiku, not air/OS): the image of
# $VERSION ($COMMIT, $ARCHIVE), made by airos-ci sdk/build-release-sdk.sh.
# Compiler (CROSS) and host rc and xres (HOST_TOOLS) are copies of the air/OS
# $ARCH SDK's; TOOLS, ATTRS and MIMEDB are that SDK's (use them under its lock).
AIROS_ARCH=$ARCH
AIROS_SDK_NAME=$NAME
HAIKU_RELEASE=$RELEASE
HAIKU_TARGET_NAME="$TARGET_NAME"
HAIKU_REVISION=$VERSION
HAIKU_SHA=$COMMIT
HAIKU_BUILD=$HAIKU_BUILD
HAIKU_PACKAGES=$SDK/packages
CROSS=$SDK/cross-tools/bin/$TRIPLET-
HOST_TOOLS=$SDK/host-tools
TRIPLET=$TRIPLET
SYSROOT=$SDK/sysroot
TOOLS=$BASE_TOOLS
ATTRS=$ATTRS
MIMEDB=$MIMEDB
UNWIND_SPECS=$SDK/shared-unwinder.specs
# Compression of the packages made for it (empty: the package tool's
# default, zstd; zlib for a system that cannot read zstd packages)
HAIKU_PACKAGE_COMPRESSION=$PACKAGE_COMPRESSION
# Haiku libraries the image lacks, which programs carry (empty: none)
COMPAT_LIBS=$( [[ ${#COMPAT[@]} == 0 ]] || echo "$SDK/compat/lib")
EOF
echo "$VERSION" > "$new/revision"
rm -rf "$SDK.old"
[[ -e $SDK ]] && mv "$SDK" "$SDK.old"
mv "$new" "$SDK"
rm -rf "$SDK.old"

# The server's trees belong to the group (CI and people replace each
# other's), but packages carry 0755 directories and 0700 ones, and the
# package tool gives what it extracts the user's own group.
chgrp -R -h "$(stat -c %G "$AIROS_SDK")" "$SDK"
chmod -R g+rwX "$SDK"
echo "SDK ready: $SDK ($VERSION; $(ls "$SDK/packages" | wc -l) packages)"
