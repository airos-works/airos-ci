#!/usr/bin/env bash
# build-rclone.sh ARCH
#
# rclone (https://rclone.org), which syncs files with cloud storage, as the
# package "rclone" for x86_64, arm64 or riscv64: the command for the Terminal
# and the engine of Cloud Storage, the Haiku tree's preferences panel and its
# cloud_storage_server. From airos-works/rclone at the commit pinned in
# forks/forks.lock.json (branch airos: upstream's release with the Haiku port
# in airos/), built by the fork's own airos/build.sh: Go cross-compiles it
# without cgo, so it needs the air/OS Go toolchain
# ($AIROS_TOOLCHAIN/go-haiku, as the Docker stack) and nothing of the SDK but
# its package tool, which is why riscv64 has it too.
#
# The modules it is built from are downloaded once into
# $AIROS_CACHE/rclone/gopath (go.sum pins each of them); "go mod vendor" then
# copies them into the checkout, where airos/build.sh adds the fork's Haiku
# files to them.
#
# The package goes into the pool ($AIROS_PACKAGES/ARCH); images/build-image.sh
# runs this with every image build and puts it in the image. Nothing to do
# while the pin and this script stay the same.
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-rclone.sh x86_64|arm64|riscv64}
case $ARCH in
	x86_64) GOARCH=amd64 ;;
	arm64) GOARCH=arm64 ;;
	riscv64) GOARCH=riscv64 ;;
	*) die "unknown architecture $ARCH" ;;
esac
if [[ ${AIROS_LOCKED:-} != haiku-$ARCH ]]; then
	exec env AIROS_LOCKED=haiku-$ARCH flock "$AIROS_LOCKS/haiku-$ARCH.lock" "$0" "$@"
fi
export AIROS_ARCH=$ARCH
. "$AIROS_CI/lib/sdk.sh"
. "$AIROS_CI/lib/fork.sh"

# Raised when the package changes and the fork does not.
PACKAGING=1

GO_HAIKU_TOOLCHAIN=${GO_HAIKU_TOOLCHAIN:-$AIROS_TOOLCHAIN/go-haiku}
[[ -x $GO_HAIKU_TOOLCHAIN/bin/go ]] || die "no air/OS Go toolchain at $GO_HAIKU_TOOLCHAIN"

W=$AIROS_WORK/rclone-$ARCH
COMMIT=$(fork_info rclone commit)
STAMP="$COMMIT $(sha256sum "$0" | cut -c1-16) $("$GO_HAIKU_TOOLCHAIN/bin/go" version | cut -d' ' -f3)"
if [[ ${FORCE:-0} != 1 && -f $W/stamp && $(cat "$W/stamp") == "$STAMP" ]] \
		&& compgen -G "$AIROS_PACKAGES/$ARCH/rclone-[0-9]*-$ARCH.hpkg" > /dev/null; then
	echo "== rclone ${COMMIT:0:12} for $ARCH (up to date)"
	exit 0
fi

note "rclone for $ARCH"
mkdir -p "$W" "$AIROS_CACHE/rclone" "$AIROS_PACKAGES/$ARCH"
fork_checkout rclone "$W/src"
src=$W/src

# upstream's version, and how far the fork is from it: 1.76.0-6
version=$(tr -d ' \n' < "$src/VERSION")
version=${version#v}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "rclone's VERSION is \"$version\""
base=$(fork_info rclone base_commit)
commits=$(git -C "$src" rev-list --count "$base"..HEAD)
revision=$((commits + PACKAGING))

env GOROOT="$GO_HAIKU_TOOLCHAIN" GOARCH=$GOARCH \
	GOPATH="$AIROS_CACHE/rclone/gopath" GOCACHE="$AIROS_CACHE/rclone/go-build" \
	GOFLAGS= GOMODCACHE= \
	"$src/airos/build.sh" "$W/rclone" > "$W/build.log" 2>&1 \
	|| { tail -40 "$W/build.log"; die "rclone: the build failed"; }
# what was built is what was asked for
description=$(file -b "$W/rclone")
case $ARCH in
	x86_64) machine="x86-64" ;;
	arm64) machine="ARM aarch64" ;;
	riscv64) machine="RISC-V" ;;
esac
[[ $description == *"$machine"* ]] || die "rclone is not a $ARCH program: $description"

pkg=$W/package
rm -rf "$pkg"
mkdir -p "$pkg/bin" "$pkg/documentation/packages/rclone" "$pkg/documentation/man/man1"
install -m 755 "$W/rclone" "$pkg/bin/rclone"
install -m 644 "$src/COPYING" "$pkg/documentation/packages/rclone/COPYING"
install -m 644 "$src/airos/README.md" "$pkg/documentation/packages/rclone/README-airos.md"
install -m 644 "$src/rclone.1" "$pkg/documentation/man/man1/rclone.1"
cat > "$pkg/.PackageInfo" <<INFO
name			rclone
version			$version-$revision
architecture	$ARCH
summary			"Sync files with cloud storage"
description		"rclone $version, a command line program that syncs files and folders with Dropbox, Google Drive, OneDrive, Proton Drive, S3, WebDAV, SFTP and more than seventy other storage services. Cloud Storage, in the Deskbar's Preferences, keeps folders in sync with it. Built by air/OS CI from $(fork_info rclone url) at $COMMIT (branch $(fork_info rclone branch)): the Haiku port is in its airos directory. It cannot mount remotes and does not update itself; BFS attributes are not synced."
packager		"air/OS CI"
vendor			"air/OS"
copyrights {
	"2012 Nick Craig-Wood"
}
licenses {
	"MIT"
}
urls {
	"https://rclone.org/"
}
source-urls {
	"$(fork_info rclone url)"
}
provides {
	rclone = $version
	cmd:rclone = $version
}
requires {
	haiku >= r1~beta6
}
INFO

file=$AIROS_PACKAGES/$ARCH/rclone-$version-$revision-$ARCH.hpkg
with_lock packages-$ARCH bash -c 'rm -f "$1"/rclone-[0-9]*-"$2".hpkg' _ "$AIROS_PACKAGES/$ARCH" "$ARCH"
chmod -R go-w "$pkg"
# zstd as the other packages of x86_64 and arm64 images; riscv64 as its tree
# compresses its own (the package tool's default there).
compression=(-z zstd)
[[ $ARCH != riscv64 ]] || compression=()
"$TOOLS/package/package" create -q "${compression[@]}" -C "$pkg" "$file"
chmod -R g+w "$pkg"
"$TOOLS/package/package" list -p "$file" > "$W/package.list"
grep -qx "bin/rclone" "$W/package.list" || die "$file has no bin/rclone"
echo "$STAMP" > "$W/stamp"
echo "package: $file ($(du -h "$file" | cut -f1))"
