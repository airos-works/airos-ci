#!/usr/bin/env bash
# summit/build-tor.sh ARCH
#
# The summit_tor package: what Summit's private windows with Tor (summit#330,
# #331, #332) run, in /boot/system/lib/summit-tor:
#
#   tor           tor from airos-works/tor (the release tarball with the
#                 HaikuPorts Haiku port), with libevent (airos-works/libevent)
#                 linked in statically, client only (no relay or directory
#                 authority modules)
#   lyrebird      every pluggable transport Tor Browser uses (obfs4, meek,
#                 WebTunnel, Snowflake), from airos-works/lyrebird (branch
#                 airos: the Haiku port in airos/), built by the fork's
#                 airos/build.sh with the air/OS Go toolchain
#                 ($AIROS_TOOLCHAIN/go-haiku) and no cgo
#   bridges.json  Tor Browser's built-in bridges (summit/tor/bridges.json)
#
# Summit does not require the package: it installs it the first time a Tor
# window is opened (the release's summit_tor asset), and its updater keeps it
# current after that. build-summit.sh runs this after the engine; the package
# goes into $JOBTMP/out-tor-SDK_NAME, the pool and $OUT_LIST, so it is
# published with Summit's. Against the Summit SDK snapshot (summit/lib.sh),
# for air/OS and for a stock Haiku release (AIROS_TARGET) alike: tor links the
# system's OpenSSL 3 (the image's, the release's, or for arm64 Haiku, which
# has none, a copy the engine package carries in lib/summit-webkit/lib, which
# tor's RPATH names; summit/build-deps.sh puts its pkg-config files in
# $P/openssl3). The engine's own OpenSSL 4 is for the engine and its curl.
#
# Nothing is rebuilt while the forks, the bridges, the SDK, the Go toolchain
# and this script stay the same.
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-tor.sh x86_64|arm64}
case $ARCH in
	x86_64) GOARCH=amd64 machine="x86-64" ;;
	arm64) GOARCH=arm64 machine="ARM aarch64" ;;
	*) die "summit_tor is built for x86_64 and arm64, not $ARCH" ;;
esac
SDK_NAME=$(sdk_name "$ARCH")
if [[ ${AIROS_SUMMIT_LOCKED:-} != summit-$SDK_NAME ]]; then
	exec env AIROS_SUMMIT_LOCKED=summit-$SDK_NAME flock "$AIROS_LOCKS/summit-$SDK_NAME.lock" "$0" "$@"
fi
. "$AIROS_CI/summit/lib.sh"
. "$AIROS_CI/lib/fork.sh"
summit_sdk
# The host's package tool, from the SDK (the snapshot has no build tools).
TOOLS=$(. "$AIROS_SDK/$SDK_NAME/env.sh" && echo "$TOOLS")
[[ -x $TOOLS/package/package ]] || die "no package tool in $TOOLS"
JOBTMP=${RUNNER_TEMP:-$AIROS_WORK/tmp-summit}
OUT_LIST=${OUT_LIST:-$JOBTMP/packages.txt}

# Raised when the package changes and the forks do not.
PACKAGING=2

P=$SUMMIT_ROOT/deps
SSL_PC=$P/openssl3/lib/pkgconfig
[[ -f $SSL_PC/openssl.pc ]] || die "no OpenSSL 3 in $P/openssl3; run summit/build-deps.sh $ARCH"
GO_HAIKU_TOOLCHAIN=${GO_HAIKU_TOOLCHAIN:-$AIROS_TOOLCHAIN/go-haiku}
[[ -x $GO_HAIKU_TOOLCHAIN/bin/go ]] || die "no air/OS Go toolchain at $GO_HAIKU_TOOLCHAIN"
BRIDGES=$AIROS_CI/summit/tor/bridges.json
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["obfs4"] and d["snowflake"]' "$BRIDGES" \
	|| die "$BRIDGES has no obfs4 or Snowflake bridges"
JOBS=${JOBS:-$(( $(nproc) < 16 ? $(nproc) : 16 ))}

W=$AIROS_WORK/summit-tor-$SDK_NAME
STAMP="$(fork_info tor commit) $(fork_info libevent commit) $(fork_info lyrebird commit) $HAIKU_REVISION"
STAMP+=" $(cat "$0" "$BRIDGES" "$SSL_PC/openssl.pc" | sha256sum | cut -c1-16)"
STAMP+=" $("$GO_HAIKU_TOOLCHAIN/bin/go" version | cut -d' ' -f3) $PACKAGING"
out=$JOBTMP/out-tor-$SDK_NAME
rm -rf "$out"
mkdir -p "$W" "$out"

if [[ ${FORCE:-0} == 1 || ! -f $W/stamp || $(cat "$W/stamp") != "$STAMP" ]] \
		|| ! compgen -G "$W/summit_tor-[0-9]*-$ARCH.hpkg" > /dev/null; then
	note "summit_tor for $SDK_NAME"
	rm -f "$W/stamp" "$W"/summit_tor-*.hpkg
	fork_checkout libevent "$W/libevent"
	fork_checkout tor "$W/tor"
	fork_checkout lyrebird "$W/lyrebird"
	# A checkout gives every file the same time, and make would then run
	# automake again: the generated files are made newer than their inputs,
	# in the order the autotools make them (the forks change no input).
	for tree in "$W/libevent" "$W/tor"; do
		now=$(date +%s)
		find "$tree" -path "$tree/.git" -prune -o -type f -exec touch -d "@$((now - 100))" {} +
		find "$tree" -path "$tree/.git" -prune -o -name aclocal.m4 -exec touch -d "@$((now - 80))" {} +
		find "$tree" -path "$tree/.git" -prune -o \( -name configure -o -name '*.h.in' \) -exec touch -d "@$((now - 60))" {} +
		find "$tree" -path "$tree/.git" -prune -o -name Makefile.in -exec touch -d "@$((now - 40))" {} +
	done

	export CC="${CROSS}gcc --sysroot=$SYSROOT -specs=$UNWIND_SPECS"
	export AR=${CROSS}ar RANLIB=${CROSS}ranlib STRIP=${CROSS}strip NM=${CROSS}nm
	export PKG_CONFIG_LIBDIR=$P/lib/pkgconfig PKG_CONFIG_PATH= PKG_CONFIG_SYSROOT_DIR=
	BUILD_TRIPLET=$(uname -m)-pc-linux-gnu

	# libevent: static, without its OpenSSL layer (tor does its own TLS).
	ev=$W/libevent-prefix
	rm -rf "$ev" "$W/libevent/_b"
	mkdir -p "$W/libevent/_b"
	(
		cd "$W/libevent/_b"
		CPPFLAGS="-D_BSD_SOURCE" CFLAGS="-O2 -fPIC" LIBS="-lbsd -lnetwork" \
			../configure --host="$TRIPLET" --build="$BUILD_TRIPLET" --prefix="$ev" \
			--disable-shared --enable-static --disable-openssl --disable-mbedtls --disable-samples \
			--disable-libevent-regress --disable-debug-mode
		make -j"$JOBS"
		make install
	) > "$W/libevent.log" 2>&1 || { tail -40 "$W/libevent.log"; die "libevent: the build failed (log: $W/libevent.log)"; }

	# tor, client only. No backtraces (libexecinfo is not on every Haiku),
	# no compression libraries beyond zlib, no seccomp or systemd.
	ssl_cflags=$(PKG_CONFIG_LIBDIR=$SSL_PC pkg-config --cflags openssl)
	ssl_libdir=$(PKG_CONFIG_LIBDIR=$SSL_PC pkg-config --variable=libdir openssl)
	rm -rf "$W/tor/_b"
	mkdir -p "$W/tor/_b"
	(
		cd "$W/tor/_b"
		CPPFLAGS="-D_BSD_SOURCE -DB_USE_POSITIVE_POSIX_ERRORS $ssl_cflags" \
		LDFLAGS="-Wl,-rpath,\$ORIGIN/../summit-webkit/lib -L$ssl_libdir -Wl,-rpath-link,$ssl_libdir -Wl,-rpath-link,$SYSROOT/boot/system/lib -Wl,--hash-style=both" \
		LIBS="-lbsd -lposix_error_mapper" \
		ac_cv_header_execinfo_h=no ac_cv_search_backtrace=no ac_cv_func_backtrace=no \
			../configure --host="$TRIPLET" --build="$BUILD_TRIPLET" --prefix=/boot/system \
			--disable-asciidoc --disable-manpage --disable-html-manual --disable-dependency-tracking \
			--disable-lzma --disable-zstd --disable-unittests --disable-module-relay \
			--disable-module-dirauth --enable-static-libevent --with-libevent-dir="$ev" \
			--with-openssl-dir="${ssl_libdir%/*}" --disable-tool-name-check --disable-systemd \
			--disable-seccomp --disable-libscrypt
		make -j"$JOBS" src/app/tor
	) > "$W/tor.log" 2>&1 || { tail -40 "$W/tor.log"; die "tor: the build failed (log: $W/tor.log)"; }
	version=$(sed -n 's/^#define VERSION "\(.*\)"$/\1/p' "$W/tor/_b/orconfig.h")
	[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "tor's version is \"$version\""

	# lyrebird: the modules are downloaded once into the cache (go.sum pins them).
	mkdir -p "$AIROS_CACHE/lyrebird"
	env GOROOT="$GO_HAIKU_TOOLCHAIN" GOARCH=$GOARCH \
		GOPATH="$AIROS_CACHE/lyrebird/gopath" GOCACHE="$AIROS_CACHE/lyrebird/go-build" \
		GOFLAGS= GOMODCACHE= LYREBIRD_VERSION="$(fork_info lyrebird commit | cut -c1-12)-airos" \
		"$W/lyrebird/airos/build.sh" "$W/lyrebird.bin" > "$W/lyrebird.log" 2>&1 \
		|| { tail -40 "$W/lyrebird.log"; die "lyrebird: the build failed (log: $W/lyrebird.log)"; }

	for program in "$W/tor/_b/src/app/tor" "$W/lyrebird.bin"; do
		description=$(file -b "$program")
		[[ $description == *"$machine"* ]] || die "$program is not a $ARCH program: $description"
	done
	# Only what Haiku and the engine's OpenSSL have.
	needed=$("${CROSS}readelf" -d "$W/tor/_b/src/app/tor" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | sort | tr '\n' ' ')
	for lib in $needed; do
		case $lib in
			libroot.so|libnetwork.so|libbsd.so|libgcc_s.so.1|libz.so.1|libssl.so.3|libcrypto.so.3) ;;
			*) die "tor needs $lib, which summit_tor does not provide for" ;;
		esac
	done

	pkg=$W/package
	rm -rf "$pkg"
	mkdir -p "$pkg/lib/summit-tor" "$pkg/documentation/packages/summit_tor"
	install -m 755 "$W/tor/_b/src/app/tor" "$pkg/lib/summit-tor/tor"
	"$STRIP" "$pkg/lib/summit-tor/tor"
	install -m 755 "$W/lyrebird.bin" "$pkg/lib/summit-tor/lyrebird"
	install -m 644 "$BRIDGES" "$pkg/lib/summit-tor/bridges.json"
	install -m 644 "$W/tor/LICENSE" "$pkg/documentation/packages/summit_tor/LICENSE-tor"
	install -m 644 "$W/libevent/LICENSE" "$pkg/documentation/packages/summit_tor/LICENSE-libevent"
	install -m 644 "$W/lyrebird/LICENSE" "$pkg/documentation/packages/summit_tor/LICENSE-lyrebird"

	commits=$(( $(git -C "$W/tor" rev-list --count HEAD) - 1 ))
	revision=$((commits + PACKAGING))
	# OpenSSL 3: the system's (a requirement), or, where the system has
	# none (arm64 Haiku), the copy summit_webkit carries.
	if [[ -e $P/openssl3/lib/libssl.so.3 ]]; then
		ssl_requires=$'\tsummit_webkit'
	else
		ssl_requires=$'\tlib:libssl\n\tlib:libcrypto'
	fi
	haiku_requires="haiku >= r1~beta6"
	# stock Haiku: the release, not the SDK's hrev (Summit #554)
	[[ $SDK_NAME == "$ARCH" ]] || haiku_requires="haiku >= ${HAIKU_REVISION%%_*}"
	cat > "$pkg/.PackageInfo" <<INFO
name			summit_tor
version			$version-$revision
architecture	$ARCH
summary			"Tor for Summit's private windows with Tor"
description		"What Summit's private windows with Tor run, in /boot/system/lib/summit-tor: tor $version, client only (airos-works/tor $(fork_info tor commit | cut -c1-12), with libevent linked in), lyrebird (obfs4, meek, WebTunnel and Snowflake bridges; airos-works/lyrebird $(fork_info lyrebird commit | cut -c1-12)) and Tor Browser's built-in bridges. Summit starts its own tor from here with a data folder in its profile, and stops it with the last Tor window; it does not run as a system service. Summit installs this package the first time a Tor window is opened. This is not Tor Browser, and does not protect as well as it does."
packager		"air/OS CI"
vendor			"air/OS"
copyrights {
	"2001-2004 Roger Dingledine"
	"2004-2006 Roger Dingledine, Nick Mathewson"
	"2007-2026 The Tor Project, Inc."
	"2000-2012 Niels Provos and Nick Mathewson (libevent)"
	"2013-2026 Yawning Angel and The Tor Project (lyrebird)"
}
licenses {
	"BSD (3-clause)"
	"BSD (2-clause)"
}
urls {
	"https://www.torproject.org/"
}
source-urls {
	"$(fork_info tor url)"
	"$(fork_info libevent url)"
	"$(fork_info lyrebird url)"
}
provides {
	summit_tor = $version
}
requires {
	$haiku_requires
	lib:libz
$ssl_requires
}
INFO
	file=$W/summit_tor-$version-$revision-$ARCH.hpkg
	chmod -R go-w "$pkg"
	"$TOOLS/package/package" create -q -z zstd -C "$pkg" "$file" 2>/dev/null \
		|| "$TOOLS/package/package" create -q -C "$pkg" "$file"
	chmod -R g+w "$pkg"
	"$TOOLS/package/package" list -p "$file" > "$W/package.list"
	for path in lib/summit-tor/tor lib/summit-tor/lyrebird lib/summit-tor/bridges.json; do
		grep -qx "$path" "$W/package.list" || die "$file has no $path"
	done
	echo "$STAMP" > "$W/stamp"
else
	echo "== summit_tor for $SDK_NAME (up to date)"
fi

package=$(compgen -G "$W/summit_tor-[0-9]*-$ARCH.hpkg" | head -1)
cp "$package" "$out/"
package=$out/$(basename "$package")
if [[ $SDK_NAME == "$ARCH" ]]; then
	pool=$AIROS_PACKAGES/$ARCH
else
	pool=$AIROS_DATA/packages-$AIROS_TARGET/$ARCH
fi
mkdir -p "$pool"
with_lock "packages-$SDK_NAME" bash -c '
	rm -f "$1"/summit_tor-[0-9]*-"$2".hpkg
	cp "$3" "$1/"' _ "$pool" "$ARCH" "$package"
echo "$package" >> "$OUT_LIST"
echo "package: $package ($(du -h "$package" | cut -f1))"
