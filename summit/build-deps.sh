#!/usr/bin/env bash
# summit/build-deps.sh ARCH (AIROS_TARGET=r1beta6: for stock Haiku R1/beta6)
#
# The third-party libraries of Summit's WebKit engine, cross-built from the
# airos-works forks (forks/forks.lock.json) into a prefix of their own,
# $AIROS_ROOT/summit/SDK_NAME/deps (include/, lib/, lib/pkgconfig/). The engine
# links them and the summit_webkit package carries them privately in
# /boot/system/lib/summit-webkit/lib, as Summit's own arm64 build does
# (summit: engine/arm64/build-deps.sh, tools/pi/build-gl-deps.sh and
# tools/pi/build-deps-gnu-hash.sh):
#
#   zlib (the SDK's), OpenSSL 3 (the image's: pkg-config files only, for
#   tor), nghttp2, libpsl, SQLite, libxml2, libxslt, libjpeg-turbo, libpng,
#   libwebp, Little-CMS, Brotli, WOFF2, libzip, ICU 78.3, for GL compositing
#   FreeType, Expat, Fontconfig, HarfBuzz (with ICU) and libepoxy (EGL from
#   the GL stack, deps/build-gl.sh), for AVIF images dav1d and libavif, for
#   JPEG XL images highway and libjxl, for WebGPU Dawn, and the TLS stack.
#
# The TLS stack is Summit's own on every target (summit#353): OpenSSL 4
# (libssl.so.4 and libcrypto.so.4, beside the system's .so.3, which nothing
# else in the OS stops using), and built against it nghttp3, ngtcp2 (QUIC:
# curl's HTTP/3 and the engine's WebTransport) and curl with Encrypted
# Client Hello (--enable-ech --enable-httpsrr: the ECHConfig comes from the
# HTTPS record of curl's DNS-over-HTTPS lookup). OpenSSL 4 has ECH, 3.5 has
# not. The engine and the browser link these; the summit_webkit package
# carries them. Release tarballs at the versions of the image's recipes
# (deps/recipes/{nghttp3,ngtcp2,curl}.sh), OpenSSL's below. OPENSSLDIR stays
# /boot/system/data/ssl: the system's CA bundle and settings. Symbol versions
# (OPENSSL_4.0.0, OPENSSL_3.0.0) keep the two OpenSSLs apart in a process
# that loads both, and only the engine's libraries are found under the
# names libcurl.so.4, libngtcp2*.so and libnghttp3.so.9 there (its rpath).
# tor (summit/build-tor.sh) stays on the system's OpenSSL 3: its pkg-config
# files are in $P/openssl3.
#
# For stock arm64 Haiku (AIROS_TARGET=r1beta6: a nightly, the minimum image,
# with no HaikuPorts) the prefix also has what that image lacks: OpenSSL 3
# for tor (built as the air/OS images' airos_openssl, deps/recipes/openssl.sh,
# into $P/openssl3; the engine package carries it), a CA
# bundle (curl's extract of Mozilla's roots, which curl is built to use),
# Scintilla and Lexilla (the developer tools' text views; HaikuPorts has them
# on x86_64), and the Media Kit and Game Kit of the image's own commit
# (COMPAT_LIBS, sdk/build-release-sdk.sh).
#
# For x86_64 (air/OS, and a Haiku release with AIROS_TARGET=r1beta6) only
# ICU 78, libzip, libepoxy, highway, libjxl, Dawn and the TLS stack are built
# (HaikuPorts' libjxl is 0.6, older than WebKit takes): the image has the others, and the
# engine links those (summit/lib.sh SYSLIBS) instead of carrying copies (a
# system add-on in the same process, such as the Media Kit's FFmpeg reader
# with libass and Fontconfig, would get the engine's older copy and fail to
# load). Their pkg-config files go into the prefix, and their headers come
# after the prefix's (-isystem): WebKit includes some without CMake's help
# (execinfo.h).
#
# Every library gets a GNU hash table and binds its own functions at link time
# (Haiku's runtime_loader resolves every symbol at load; on the Pi the SysV
# hash chains cost seconds of start-up), and the hardening of
# summit/hardening.sh (summit#458): the stack protector, FORTIFY where the
# SDK's libroot has the checking functions, -z relro -z now -z noexecstack.
#
# A library is rebuilt when its fork commit or its recipe below changes, or
# when one built before it was rebuilt.
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-deps.sh x86_64|arm64}
SDK_NAME=$(sdk_name "$ARCH")
if [[ ${AIROS_SUMMIT_LOCKED:-} != summit-$SDK_NAME ]]; then
	exec env AIROS_SUMMIT_LOCKED=summit-$SDK_NAME flock "$AIROS_LOCKS/summit-$SDK_NAME.lock" "$0" "$@"
fi
. "$AIROS_CI/summit/lib.sh"
. "$AIROS_CI/lib/fork.sh"
summit_sdk

P=$SUMMIT_ROOT/deps
W=$AIROS_WORK/summit-deps-$SDK_NAME
mkdir -p "$P/lib/pkgconfig" "$P/include" "$W"
case $ARCH in arm64) PROCESSOR=aarch64 ;; x86_64) PROCESSOR=x86_64 ;; esac
LINK="-Wl,--hash-style=both -Wl,-Bsymbolic-functions"

# The hardening of what Summit's packages carry (summit/hardening.sh,
# summit#458): the stack protector, FORTIFY where the SDK's libroot has its
# checking functions, -z relro -z now -z noexecstack.
. "$AIROS_CI/summit/hardening.sh"
HARDEN_C=$SUMMIT_HARDEN_CFLAGS HARDEN_LD=$SUMMIT_HARDEN_LDFLAGS

export CC="${CROSS}gcc --sysroot=$SYSROOT -specs=$UNWIND_SPECS"
export CXX="${CROSS}g++ --sysroot=$SYSROOT -specs=$UNWIND_SPECS"
export AR=${CROSS}ar RANLIB=${CROSS}ranlib STRIP=${CROSS}strip NM=${CROSS}nm LD=${CROSS}ld
export CPPFLAGS="-I$P/include" CFLAGS="-O2 -fPIC $HARDEN_C -I$P/include" CXXFLAGS="-O2 -fPIC $HARDEN_C -I$P/include"
export LDFLAGS="-L$P/lib -Wl,-rpath-link,$P/lib -Wl,-rpath-link,$SYSROOT/boot/system/lib $LINK $HARDEN_LD"
export PKG_CONFIG_LIBDIR=$P/lib/pkgconfig PKG_CONFIG_PATH= PKG_CONFIG_SYSROOT_DIR=
BUILD_TRIPLET=$(uname -m)-pc-linux-gnu
# A Haiku release without OpenSSL or CA certificates (arm64: the minimum
# image): the prefix has its own, and the engine package carries them.
OWN_OPENSSL=0 OWN_CA=0
if [[ $SDK_NAME != "$ARCH" ]]; then
	[[ -f $DEPS/develop/lib/pkgconfig/openssl.pc ]] || OWN_OPENSSL=1
	[[ -f $SYSROOT/boot/system/data/ssl/CARootCertificates.pem ]] || OWN_CA=1
fi
# Where the engine package puts the CA bundle (build-app-packages.sh
# build_summit_webkit: the prefix's etc/ssl), for curl's default.
CA_BUNDLE=/boot/system/data/ssl/CARootCertificates.pem
((OWN_CA == 0)) || CA_BUNDLE=/boot/system/lib/summit-webkit/etc/ssl/CARootCertificates.pem
CACERT_URL=https://curl.se/ca/cacert-2026-11-05.pem
CACERT_SHA256=427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285
# Summit's OpenSSL (the latest 4.0 release), with the Haiku changes of the
# image's 3.5 (summit/patches/openssl-4.0.4.patchset: the haiku-aarch64
# target, os-dep/haiku.h from assembler, armcap's probe catching SIGBUS) and
# versioned symbols (OPENSSL_4.0.0), which Haiku's target lacks: the
# runtime_loader binds a versioned reference only to that version, so the
# engine's references never land in a system OpenSSL 3 loaded beside it.
# Also in it, until 4.0.5 (due 26 January 2027), from upstream's openssl-4.0
# branch: 14ee9c797209 (CVE-2026-121481, EVP_EncodeBlock) and a1e718ca936e
# (CVE-2026-120664, RFC 3779 extensions). Drop both with the new version.
OPENSSL4_URL=https://github.com/openssl/openssl/releases/download/openssl-4.0.4/openssl-4.0.4.tar.gz
OPENSSL4_SHA256=88224ea8adb1e1802465e2c9095decc7ab8b44b55b9bcf734745bfc2acfa4cd2
OPENSSL4_PATCHES=$AIROS_CI/summit/patches/openssl-4.0.4.patchset

TC=$SUMMIT_ROOT/toolchain.cmake
cat > "$TC" <<EOF
# written by airos-ci summit/build-deps.sh
set(CMAKE_SYSTEM_NAME Haiku)
set(CMAKE_SYSTEM_PROCESSOR $PROCESSOR)
set(CMAKE_SYSROOT $SYSROOT)
set(CMAKE_C_COMPILER ${CROSS}gcc)
set(CMAKE_CXX_COMPILER ${CROSS}g++)
set(CMAKE_AR ${CROSS}ar CACHE FILEPATH "")
set(CMAKE_RANLIB ${CROSS}ranlib CACHE FILEPATH "")
set(CMAKE_STRIP ${CROSS}strip CACHE FILEPATH "")
set(CMAKE_FIND_ROOT_PATH $P${SYSLIBS:+ ${SYSLIBS%/boot/system} $SYSLIBS/develop $SYSLIBS} $DEPS/develop $DEPS $SYSROOT/boot/system/develop $SYSROOT/boot/system)
set(CMAKE_PREFIX_PATH $P)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(CMAKE_C_FLAGS_INIT "-I$P/include${SYSLIBS:+ -isystem $SYSLIBS/develop/headers}")
set(CMAKE_CXX_FLAGS_INIT "-I$P/include${SYSLIBS:+ -isystem $SYSLIBS/develop/headers}")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-specs=$UNWIND_SPECS -L$P/lib${SYSLIBS:+ -L$SYSLIBS/develop/lib} -Wl,-rpath-link,$P/lib${SYSLIBS:+ -Wl,-rpath-link,$SYSLIBS/lib} -Wl,-rpath-link,$DEPS/lib -Wl,-rpath-link,$SYSROOT/boot/system/lib")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-specs=$UNWIND_SPECS -L$P/lib${SYSLIBS:+ -L$SYSLIBS/develop/lib} -Wl,-rpath-link,$P/lib${SYSLIBS:+ -Wl,-rpath-link,$SYSLIBS/lib} -Wl,-rpath-link,$DEPS/lib -Wl,-rpath-link,$SYSROOT/boot/system/lib $LINK")
set(ENV{PKG_CONFIG_LIBDIR} "$P/lib/pkgconfig")
set(ENV{PKG_CONFIG_SYSROOT_DIR} "")
EOF

# A git checkout gives the files one time in no particular order, and make
# would regenerate aclocal.m4, configure and Makefile.in with the host's
# autotools. Put the tree a few minutes in the past and the generated files
# after their sources (still in the past: configure checks the clock).
autotools_times() {
	local now
	now=$(date +%s)
	find . -exec touch -h -d "@$((now - 300))" {} +
	find . -name aclocal.m4 -exec touch -d "@$((now - 200))" {} +
	find . \( -name configure -o -name Makefile.in -o -name config.h.in \) -exec touch -d "@$((now - 100))" {} +
}
ac() { # ac [configure arguments]: autotools build in _b, installed into the prefix
	autotools_times
	rm -rf _b
	mkdir _b
	cd _b
	../configure --host="$TRIPLET" --build="$BUILD_TRIPLET" --prefix="$P" --libdir="$P/lib" \
		--enable-shared --disable-static "$@"
	make -j"$JOBS"
	make install
}
# No CMAKE_POSITION_INDEPENDENT_CODE: it compiles executables with -fPIE, and
# Haiku links executables as shared objects, which x86_64 ld then refuses.
# Shared libraries get -fPIC anyway.
cm() { # cm [cmake arguments]; CMake 4 refuses projects that ask for < 3.5 (WOFF2)
	rm -rf _b
	cmake -S . -B _b -G Ninja -DCMAKE_TOOLCHAIN_FILE="$TC" -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
		-DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON "$@"
	ninja -C _b -j"$JOBS"
	ninja -C _b install
}

# meson_list WORD...: ", 'WORD'" for each, for a meson cross file's lists
meson_list() {
	local word
	for word in "$@"; do printf ", '%s'" "$word"; done
}

# --- recipes: one function per library, run in the fork's checkout ---------

r_zlib() { # the SDK's zlib, visible in the prefix for every consumer
	cp -a "$SYSROOT"/boot/system/develop/lib/libz.so* "$P/lib/" 2>/dev/null \
		|| cp -a "$SYSROOT"/boot/system/lib/libz.so* "$P/lib/"
	cp "$SYSROOT"/boot/system/develop/headers/{zlib,zconf}.h "$P/include/"
	local version
	version=$(sed -n 's/^#define ZLIB_VERSION "\(.*\)"/\1/p' "$P/include/zlib.h")
	printf 'prefix=%s\nlibdir=${prefix}/lib\nincludedir=${prefix}/include\nName: zlib\nDescription: zlib\nVersion: %s\nLibs: -L${libdir} -lz\nCflags: -I${includedir}\n' \
		"$P" "$version" > "$P/lib/pkgconfig/zlib.pc"
}
# fetch_verified URL SHA256 FILE: a download kept in the cache by checksum
fetch_verified() {
	if [[ ! -f $3 ]] || ! echo "$2  $3" | sha256sum -c --status; then
		mkdir -p "$(dirname "$3")"
		curl -fsSL --retry 3 -o "$3.part" "$1" && mv "$3.part" "$3"
	fi
	echo "$2  $3" | sha256sum -c --status || die "$1 does not match its SHA-256"
}
r_openssl() { # OpenSSL 3 for tor (summit/build-tor.sh): the image's (airos_openssl,
	# deps/recipes/openssl.sh) pkg-config files, in $P/openssl3. The engine
	# and curl link Summit's OpenSSL 4 (r_openssl4). (A private 3.3.2 once
	# came before the image's 3.5.9 in the engine's library path, and the
	# image's libngtcp2_crypto_ossl then missed
	# SSL_set_quic_tls_transport_params: QUIC now comes with the engine too.)
	local O=$P/openssl3
	rm -rf "$O"
	mkdir -p "$O/lib/pkgconfig"
	if ((OWN_OPENSSL)); then
		# A release without OpenSSL (arm64 Haiku): tor's own, the version
		# and patches of the air/OS images' airos_openssl, shared libraries
		# only, which the engine package carries for it. OPENSSLDIR is
		# where Haiku keeps SSL settings.
		local VERSION SOURCE_URL SOURCE_SHA256 target tarball
		eval "$(grep -E '^(VERSION|SOURCE_URL|SOURCE_SHA256)=' "$AIROS_CI/deps/recipes/openssl.sh")"
		tarball=$AIROS_CACHE/sources/openssl-$VERSION.tar.gz
		fetch_verified "$SOURCE_URL" "$SOURCE_SHA256" "$tarball"
		rm -rf _src && mkdir _src && tar -xzf "$tarball" -C _src --strip-components=1 && cd _src
		patch -s -p1 < "$AIROS_CI/deps/recipes/patches/openssl-$VERSION.patchset"
		# No SIGILL probing of the CPU's features: stock Haiku's arm64 kernel
		# panics at an undefined instruction (Summit's first start took the
		# machine down in _armv8_sm3_probe); NEON only.
		patch -s -p1 < "$AIROS_CI/summit/patches/openssl-stock-haiku-armcap.patch"
		case $ARCH in arm64) target=haiku-aarch64 ;; x86_64) target=haiku-x86_64 ;; esac
		./Configure "$target" shared no-tests no-docs --prefix="$O" --libdir=lib \
			--openssldir=/boot/system/data/ssl
		make -j"$JOBS"
		make install_sw
		return
	fi
	local dir=$DEPS/develop/lib/pkgconfig name
	for name in openssl libssl libcrypto; do
		[[ -f $dir/$name.pc ]] || die "no $name.pc in $DEPS (deps/build-deps.sh $ARCH openssl)"
		# The link names (libssl.so) are in develop/lib, the libraries in lib.
		sed -e "s|^prefix=.*|prefix=$DEPS|" -e "s|/boot/system/|$DEPS/|g" \
			-e 's|^libdir=.*|libdir=${prefix}/develop/lib|' "$dir/$name.pc" > "$O/lib/pkgconfig/$name.pc"
	done
}
r_cacert() { # a release without CA certificates (arm64 Haiku): Mozilla's roots, curl's extract
	fetch_verified "$CACERT_URL" "$CACERT_SHA256" "$AIROS_CACHE/sources/$(basename "$CACERT_URL")"
	mkdir -p "$P/etc/ssl"
	cp "$AIROS_CACHE/sources/$(basename "$CACERT_URL")" "$P/etc/ssl/CARootCertificates.pem"
}
r_compat() { # the Haiku libraries the image lacks (the Media Kit and Game Kit of arm64 Haiku)
	cp "$COMPAT_LIBS"/*.so "$P/lib/"
}
r_nghttp2() { cm -DENABLE_LIB_ONLY=ON -DBUILD_STATIC_LIBS=OFF -DENABLE_DOC=OFF; }
r_libpsl() {
	[[ -x configure ]] || autoreconf -fi
	# The Public Suffix List built in (list/, a submodule of the fork): the
	# engine's PublicSuffixStoreCurl asks psl_builtin(), and without it every
	# domain is a public suffix, so no cookie was ever stored. No IDN library
	# at run time, as before.
	ac --disable-runtime --enable-builtin --disable-man --disable-gtk-doc LIBS=-lnetwork
}
r_sqlite() {
	cd autoconf/sqlite-autoconf-3460100
	autoreconf -fi
	CFLAGS="$CFLAGS -DSQLITE_ENABLE_COLUMN_METADATA=1 -DSQLITE_ENABLE_FTS3=1 -DSQLITE_ENABLE_FTS5=1 -DSQLITE_ENABLE_UNLOCK_NOTIFY=1 -DSQLITE_SECURE_DELETE=1" \
		ac --disable-readline --enable-threadsafe
}
r_libxml2() {
	cm -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_ICONV=OFF -DLIBXML2_WITH_MODULES=OFF \
		-DLIBXML2_WITH_ICU=OFF -DLIBXML2_WITH_LZMA=OFF -DLIBXML2_WITH_ZLIB=ON \
		-DLIBXML2_WITH_TESTS=OFF -DLIBXML2_WITH_PROGRAMS=OFF -DLIBXML2_WITH_READLINE=OFF
}
r_libxslt() {
	cm -DLIBXSLT_WITH_PYTHON=OFF -DLIBXSLT_WITH_TESTS=OFF -DLIBXSLT_WITH_PROGRAMS=OFF \
		-DLIBXSLT_WITH_CRYPTO=OFF -DLIBXSLT_WITH_MODULES=OFF
}
r_libjpeg_turbo() { cm -DENABLE_STATIC=OFF -DWITH_TURBOJPEG=OFF -DWITH_JPEG8=OFF; }
r_libpng() {
	local neon=()
	[[ $ARCH != arm64 ]] || neon=(-DPNG_ARM_NEON=on)
	cm -DPNG_STATIC=OFF -DPNG_TESTS=OFF -DPNG_TOOLS=OFF "${neon[@]}"
}
r_libwebp() {
	cm -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF \
		-DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF \
		-DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF -DWEBP_BUILD_EXTRAS=OFF
}
r_lcms2() {
	[[ -x configure ]] || autoreconf -fi
	ac --without-jpeg --without-tiff
}
r_brotli() { cm -DBROTLI_DISABLE_TESTS=ON; }
r_woff2() { cm -DCANONICAL_PREFIXES=ON -DNOISY_LOGGING=OFF; }
r_libzip() {
	cm -DENABLE_COMMONCRYPTO=OFF -DENABLE_GNUTLS=OFF -DENABLE_MBEDTLS=OFF -DENABLE_OPENSSL=OFF \
		-DENABLE_BZIP2=OFF -DENABLE_LZMA=OFF -DENABLE_ZSTD=OFF -DBUILD_TOOLS=OFF \
		-DBUILD_REGRESS=OFF -DBUILD_OSSFUZZ=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF
}
r_icu() { # the native tools first (same ICU, kept per commit), then the cross build
	local host=$AIROS_ROOT/toolchain/icu-host-${FORK_COMMIT:0:12} source=$PWD/icu4c/source
	if [[ ! -f $host/config/icucross.mk ]]; then
		rm -rf "$host" && mkdir -p "$host"
		(cd "$host" && env -u CC -u CXX -u AR -u RANLIB -u STRIP -u NM -u LD -u CFLAGS \
			-u CXXFLAGS -u CPPFLAGS -u LDFLAGS "$source/runConfigureICU" Linux \
			--disable-tests --disable-samples && make -j"$JOBS")
	fi
	(cd icu4c/source && autotools_times)
	rm -rf _cross && mkdir _cross && cd _cross
	../icu4c/source/configure --host="$TRIPLET" --build="$BUILD_TRIPLET" --prefix="$P" \
		--with-cross-build="$host" --disable-tests --disable-samples --disable-extras \
		--disable-tools --enable-shared --disable-static --with-data-packaging=library
	make -j"$JOBS"
	make install
}
r_freetype() {
	cm -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_BZIP2=ON \
		-DFT_REQUIRE_PNG=ON -DFT_REQUIRE_ZLIB=ON
}
r_expat() {
	cd expat 2>/dev/null || true
	cm -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_DOCS=OFF
}
r_fontconfig() {
	# Fonts are where Haiku keeps them; the configuration is the package's
	# (lib/summit-webkit/etc/fonts), the cache the user's.
	autotools_times
	rm -rf _b && mkdir _b && cd _b
	../configure --host="$TRIPLET" --build="$BUILD_TRIPLET" --prefix="$P" --libdir="$P/lib" \
		--enable-shared --disable-static --disable-docs --disable-nls --disable-cache-build \
		--sysconfdir=/boot/system/lib/summit-webkit/etc --localstatedir=/boot/system/var \
		--with-default-fonts=/boot/system/data/fonts \
		--with-add-fonts=/boot/system/non-packaged/data/fonts,/boot/home/config/data/fonts,/boot/home/config/non-packaged/data/fonts \
		--with-cache-dir=/boot/home/config/cache/fontconfig
	make -j"$JOBS"
	make install sysconfdir="$P/etc" fc_cachedir="$PWD/unused-cache"
}
r_harfbuzz() {
	cm -DHB_HAVE_FREETYPE=ON -DHB_HAVE_ICU=ON -DHB_BUILD_UTILS=OFF -DHB_BUILD_SUBSET=OFF \
		-DHB_HAVE_GLIB=OFF -DHB_BUILD_RASTER=OFF -DHB_BUILD_VECTOR=OFF -DHB_BUILD_GPU=OFF
}
r_system() { # the image's own libraries (SYSLIBS): their pkg-config files; its
	# OpenSSL 3 for tor (in $P/openssl3: the engine's is r_openssl4's), not
	# its curl (r_libcurl's)
	local dir=$SYSLIBS/develop/lib/pkgconfig name edits
	rm -f "$P"/lib/pkgconfig/{openssl,libssl,libcrypto,libcurl}.pc
	rm -rf "$P/openssl3"
	mkdir -p "$P/openssl3/lib/pkgconfig"
	for name in openssl libssl libcrypto; do
		[[ -f $dir/$name.pc ]] || die "no $name.pc in $SYSLIBS (summit/lib.sh, sdk/build-release-sdk.sh)"
		sed -e "s|^prefix=.*|prefix=$SYSLIBS|" -e "s|/boot/system/|$SYSLIBS/|g" "$dir/$name.pc" \
			> "$P/openssl3/lib/pkgconfig/$name.pc"
	done
	for name in libnghttp2 libpsl sqlite3 libxml-2.0 libxslt libexslt \
			libjpeg libpng libpng16 libwebp libwebpdemux libwebpmux libsharpyuv lcms2 \
			libbrotlicommon libbrotlidec libbrotlienc libwoff2common libwoff2dec freetype2 expat \
			fontconfig harfbuzz harfbuzz-icu libavif; do
		[[ -f $dir/$name.pc ]] || die "no $name.pc in $SYSLIBS (summit/lib.sh, sdk/build-release-sdk.sh)"
		# HaikuPorts' files name the package's own directory. libavif's
		# Requires.private (dav1d, rav1e: for static linking) have no devel
		# packages staged, and pkg-config would fail on them.
		edits=(-e "s|^prefix=.*|prefix=$SYSLIBS|" -e "s|/boot/system/|$SYSLIBS/|g")
		[[ $name != libavif ]] || edits+=(-e '/^Requires\.private:/d')
		sed "${edits[@]}" "$dir/$name.pc" > "$P/lib/pkgconfig/$name.pc"
	done
}
r_libepoxy() {
	# EGL and GLES come from the GL stack laid over the SDK snapshot
	# (deps/build-gl.sh, summit/lib.sh); pkg-config files for it, which the
	# engine's CMake reads too.
	local gl=$SYSROOT/boot/system/develop/headers/os/opengl lib=$SYSROOT/boot/system/develop/lib pc
	[[ -f $gl/EGL/egl.h ]] || die "no EGL headers in $gl: build the GL stack first (deps/build-gl.sh)"
	for pc in egl:EGL:1.5 glesv2:GLESv2:3.2; do
		IFS=: read -r name library version <<< "$pc"
		printf 'includedir=%s\nlibdir=%s\nName: %s\nDescription: %s (libglvnd)\nVersion: %s\nLibs: -L${libdir} -l%s\nCflags: -I${includedir}\n' \
			"$gl" "$lib" "$name" "$library" "$version" "$library" > "$P/lib/pkgconfig/$name.pc"
	done
	# No sys_root: meson would prefix it to the absolute paths of the prefix's
	# pkg-config files.
	cat > _cross.ini <<EOF
[binaries]
c = '${CROSS}gcc'
cpp = '${CROSS}g++'
ar = '${CROSS}ar'
strip = '${CROSS}strip'
pkg-config = '/usr/bin/pkg-config'

[host_machine]
system = 'haiku'
cpu_family = '$PROCESSOR'
cpu = '$PROCESSOR'
endian = 'little'

[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$P/lib/pkgconfig']

[built-in options]
c_args = ['--sysroot=$SYSROOT', '-I$gl'$(meson_list $HARDEN_C)]
c_link_args = ['--sysroot=$SYSROOT', '-specs=$UNWIND_SPECS', '-L$lib', '-Wl,--hash-style=both', '-Wl,-Bsymbolic-functions'$(meson_list $HARDEN_LD)]
EOF
	rm -rf _b
	env -u CC -u CXX -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
		meson setup _b . --cross-file=_cross.ini --prefix="$P" --libdir=lib --buildtype=release \
		-Degl=yes -Dglx=no -Dx11=false -Dtests=false -Ddocs=false
	ninja -C _b -j"$JOBS"
	ninja -C _b install
}

r_dav1d() { # libavif's AV1 decoder, with its NEON code on arm64
	cat > _cross.ini <<EOF
[binaries]
c = '${CROSS}gcc'
ar = '${CROSS}ar'
strip = '${CROSS}strip'
pkg-config = '/usr/bin/pkg-config'

[host_machine]
system = 'haiku'
cpu_family = '$PROCESSOR'
cpu = '$PROCESSOR'
endian = 'little'

[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$P/lib/pkgconfig']

[built-in options]
c_args = ['--sysroot=$SYSROOT'$(meson_list $HARDEN_C)]
c_link_args = ['--sysroot=$SYSROOT', '-specs=$UNWIND_SPECS', '-Wl,--hash-style=both', '-Wl,-Bsymbolic-functions'$(meson_list $HARDEN_LD)]
EOF
	rm -rf _b
	env -u CC -u CXX -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
		meson setup _b . --cross-file=_cross.ini --prefix="$P" --libdir=lib --buildtype=release \
		-Ddefault_library=shared -Denable_tools=false -Denable_examples=false -Denable_tests=false \
		-Denable_docs=false
	ninja -C _b -j"$JOBS"
	ninja -C _b install
	# meson puts a Haiku target's pkg-config file in develop/lib/pkgconfig
	mv "$P/develop/lib/pkgconfig/dav1d.pc" "$P/lib/pkgconfig/"
}
r_libavif() { # AVIF images (WebKit's USE_AVIF): decoding only, with dav1d
	cm -DAVIF_CODEC_DAV1D=SYSTEM -DAVIF_CODEC_AOM=OFF -DAVIF_CODEC_RAV1E=OFF -DAVIF_CODEC_SVT=OFF \
		-DAVIF_CODEC_LIBGAV1=OFF -DAVIF_CODEC_AVM=OFF -DAVIF_LIBYUV=OFF -DAVIF_LIBSHARPYUV=OFF \
		-DAVIF_LIBXML2=OFF -DAVIF_JPEG=OFF -DAVIF_ZLIBPNG=OFF -DAVIF_BUILD_APPS=OFF \
		-DAVIF_BUILD_TESTS=OFF -DAVIF_BUILD_EXAMPLES=OFF
}
r_scintilla() { # a release without HaikuPorts (arm64 Haiku): the developer tools' editor
	# component, as deps/recipes/scintilla.sh builds it for the air/OS images.
	# The checkout is kept between builds and make does not see new flags
	# (summit#458's hardening was skipped as "Nothing to be done"): clean first.
	make -C haiku clean
	make -C haiku -j"$JOBS" CXX="$CXX $HARDEN_C $HARDEN_LD" AR="$AR"
	mkdir -p "$P/include/scintilla"
	cp -a bin/libscintilla.so "$P/lib/"
	cp include/ILoader.h include/ILexer.h include/Sci_Position.h include/Scintilla.h \
		include/ScintillaCall.h include/ScintillaMessages.h include/ScintillaStructures.h \
		include/ScintillaTypes.h haiku/ScintillaView.h "$P/include/scintilla/"
}
r_lexilla() { # and its lexers (deps/recipes/lexilla.sh), against Scintilla's headers,
	# which its makefile takes from ../scintilla: the checkout beside this one
	[[ -d ../scintilla/include ]] || die "no Scintilla checkout beside Lexilla's (build scintilla first)"
	make -C src clean
	make -C src -j"$JOBS" CXX="$CXX $HARDEN_C $HARDEN_LD" AR="$AR"
	mkdir -p "$P/include/lexilla"
	cp -a bin/liblexilla.so "$P/lib/"
	cp include/Lexilla.h include/SciLexer.h "$P/include/lexilla/"
}
r_highway() { # libjxl's SIMD library (runtime dispatch on x86_64, NEON on arm64)
	cm -DHWY_ENABLE_TESTS=OFF -DHWY_ENABLE_EXAMPLES=OFF -DHWY_ENABLE_CONTRIB=OFF -DBUILD_TESTING=OFF
}
r_libjxl() { # JPEG XL images (WebKit's USE_JPEGXL, Summit #154): the decoder library
	# with Brotli, Little-CMS (system or prefix) and highway; no tools, no
	# bundled third-party code (the fork has no submodules checked out).
	local off=(TOOLS DEVTOOLS DOXYGEN MANPAGES BENCHMARK EXAMPLES JNI SJPEG OPENEXR SKCMS VIEWERS
		TCMALLOC PLUGINS JPEGLI AVX512) feature options=()
	for feature in "${off[@]}"; do options+=(-DJPEGXL_ENABLE_$feature=OFF); done
	cm -DBUILD_TESTING=OFF "${options[@]}" -DJPEGXL_FORCE_SYSTEM_LCMS2=ON \
		-DJPEGXL_FORCE_SYSTEM_BROTLI=ON -DJPEGXL_FORCE_SYSTEM_HWY=ON -DJPEGXL_BUNDLE_LIBPNG=OFF
}
r_dawn() { # WebGPU (Summit #158): Dawn's Vulkan backend, libwebgpu_dawn.so
	# Dawn's dependencies at the commits its DEPS pins (googlesource; Dawn's
	# own script, no depot_tools), abseil with its Haiku patch
	# (forks/patches/abseil-cpp-dawn-haiku.patch: GetTID). Installed in a
	# prefix of its own, $P/dawn, so its webgpu/webgpu.h stays out of the
	# engine's include path (WebKit has a WebGPU.h of its own); the library
	# goes into $P/lib too, where summit_webkit's packaging finds it. Dawn
	# opens libvulkan.so.1 itself: a machine without Vulkan only has no
	# WebGPU adapter.
	# (A checkout whose submodules were cloned before FORK_SUBMODULES=0 has
	# a half-cloned ANGLE: Dawn's DEPS fetch it again.)
	rm -rf third_party/angle
	python3 tools/fetch_dawn_dependencies.py --shallow
	patch -d third_party/abseil-cpp -p1 < "$AIROS_CI/forks/patches/abseil-cpp-dawn-haiku.patch"
	rm -rf _b "$P/dawn"
	local tint_off=(CMD_TOOLS TESTS BENCHMARKS FUZZERS IR_BINARY SPV_READER WGSL_WRITER GLSL_WRITER
		GLSL_VALIDATOR HLSL_WRITER MSL_WRITER) feature options=()
	for feature in "${tint_off[@]}"; do options+=(-DTINT_BUILD_$feature=OFF); done
	cmake -S . -B _b -G Ninja -DCMAKE_TOOLCHAIN_FILE="$TC" -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$P/dawn" -DDAWN_BUILD_MONOLITHIC_LIBRARY=SHARED -DBUILD_SHARED_LIBS=OFF \
		-DDAWN_ENABLE_INSTALL=ON -DDAWN_FETCH_DEPENDENCIES=OFF -DDAWN_ENABLE_VULKAN=ON -DDAWN_ENABLE_NULL=ON \
		-DDAWN_ENABLE_D3D11=OFF -DDAWN_ENABLE_D3D12=OFF -DDAWN_ENABLE_METAL=OFF -DDAWN_ENABLE_DESKTOP_GL=OFF \
		-DDAWN_ENABLE_OPENGLES=OFF -DDAWN_ENABLE_WEBGPU_ON_WEBGPU=OFF -DDAWN_ENABLE_SPIRV_VALIDATION=OFF \
		-DDAWN_USE_X11=OFF -DDAWN_USE_WAYLAND=OFF -DDAWN_USE_GLFW=OFF -DDAWN_USE_WINDOWS_UI=OFF \
		-DDAWN_BUILD_SAMPLES=OFF -DDAWN_BUILD_TESTS=OFF -DDAWN_BUILD_BENCHMARKS=OFF \
		-DDAWN_BUILD_NODE_BINDINGS=OFF -DDAWN_BUILD_FUZZERS=OFF -DDAWN_BUILD_PROTOBUF=OFF \
		"${options[@]}" -DTINT_BUILD_WGSL_READER=ON -DTINT_BUILD_SPV_WRITER=ON \
		-DDAWN_SUPPORTS_CXX_MODULES=OFF -DEXECINFO_LIBRARY=OFF
	ninja -C _b -j"$JOBS" webgpu_dawn
	ninja -C _b install
	cp -a "$P/dawn/lib/libwebgpu_dawn.so" "$P/lib/"
	# The licences of what libwebgpu_dawn.so is made of, for the package.
	mkdir -p "$P/dawn/licenses"
	cp LICENSE "$P/dawn/licenses/dawn"
	cp third_party/abseil-cpp/LICENSE "$P/dawn/licenses/abseil-cpp"
	cp third_party/spirv-tools/src/LICENSE "$P/dawn/licenses/spirv-tools"
	cp third_party/spirv-headers/src/LICENSE "$P/dawn/licenses/spirv-headers"
	cp third_party/vulkan-headers/src/LICENSE.md "$P/dawn/licenses/vulkan-headers"
	cp third_party/vulkan-utility-libraries/src/LICENSE.md "$P/dawn/licenses/vulkan-utility-libraries"
}

# --- the TLS stack: Summit's OpenSSL 4 and what links it (summit#353) -------

# tarball_source RECIPE: deps/recipes/RECIPE.sh's release tarball (VERSION,
# SOURCE_URL, SOURCE_SHA256), checked and unpacked into ./_src
tarball_source() {
	local VERSION SOURCE_URL SOURCE_SHA256 tarball
	eval "$(grep -E '^(VERSION|SOURCE_URL|SOURCE_SHA256)=' "$AIROS_CI/deps/recipes/$1.sh")"
	tarball=$AIROS_CACHE/sources/$(basename "$SOURCE_URL")
	fetch_verified "$SOURCE_URL" "$SOURCE_SHA256" "$tarball"
	rm -rf _src && mkdir _src && tar -xf "$tarball" -C _src --strip-components=1
}
r_openssl4() { # OpenSSL 4 with ECH, shared libraries only, in the prefix itself
	local tarball=$AIROS_CACHE/sources/$(basename "$OPENSSL4_URL") target
	fetch_verified "$OPENSSL4_URL" "$OPENSSL4_SHA256" "$tarball"
	rm -rf _src && mkdir _src && tar -xzf "$tarball" -C _src --strip-components=1 && cd _src
	patch -s -p1 < "$OPENSSL4_PATCHES"
	# Stock arm64 Haiku: no SIGILL probing of the CPU (r_openssl)
	[[ $SDK_NAME == "$ARCH" || $ARCH != arm64 ]] \
		|| patch -s -p1 < "$AIROS_CI/summit/patches/openssl-stock-haiku-armcap.patch"
	rm -rf "$P/include/openssl" "$P"/lib/libssl.* "$P"/lib/libcrypto.* "$P"/lib/engines-* \
		"$P/lib/ossl-modules" "$P"/lib/pkgconfig/{openssl,libssl,libcrypto}.pc "$P/bin/openssl"
	case $ARCH in arm64) target=haiku-aarch64 ;; x86_64) target=haiku-x86_64 ;; esac
	./Configure "$target" shared no-tests no-docs --prefix="$P" --libdir=lib \
		--openssldir=/boot/system/data/ssl
	make -j"$JOBS"
	make install_sw
	grep -q '^# *define OPENSSL_NO_ECH' "$P/include/openssl/configuration.h" && die "OpenSSL without ECH"
	[[ -e $P/lib/libssl.so.4 && -e $P/lib/libcrypto.so.4 ]] || die "no libssl.so.4 or libcrypto.so.4"
	(( $("${CROSS}readelf" --dyn-syms -W "$P/lib/libssl.so.4" | grep -c '@OPENSSL_4\.0\.0') > 0 )) \
		|| die "libssl.so.4 without symbol versions"
	rm -f "$P/bin/openssl" "$P/bin/c_rehash" "$P/lib/libssl.a" "$P/lib/libcrypto.a"
}
r_nghttp3() { # HTTP/3 framing for curl
	tarball_source nghttp3
	cd _src
	ac --enable-lib-only
}
r_ngtcp2() { # QUIC on OpenSSL 4's QUIC TLS interface (libngtcp2_crypto_ossl),
	# for curl's HTTP/3 and the engine's WebTransport, which finds it through
	# $P/quic (HAIKU_QUIC_ROOT: develop/headers and develop/lib)
	tarball_source ngtcp2
	cd _src
	ac --enable-lib-only --with-openssl --without-gnutls --without-boringssl --without-wolfssl \
		--without-picotls OPENSSL_CFLAGS="-I$P/include" OPENSSL_LIBS="-L$P/lib -lssl -lcrypto"
	ls "$P"/lib/libngtcp2_crypto_ossl.so.* > /dev/null || die "ngtcp2 without its OpenSSL backend"
	mkdir -p "$P/quic/develop"
	ln -sfn ../../include "$P/quic/develop/headers"
	ln -sfn ../../lib "$P/quic/develop/lib"
}
CURL_PATCH=$AIROS_CI/deps/recipes/patches/curl-8.24.0-monotonic.patch
r_libcurl() { # curl with HTTP/3 and Encrypted Client Hello on OpenSSL 4
	tarball_source curl
	cd _src
	patch -s -p1 < "$CURL_PATCH"
	# R1/beta6 reports O_NONBLOCK for a socket created with SOCK_NONBLOCK
	# but recv() can still block. Use curl's explicit nonblocking setup.
	# Otherwise a TLS connection closing during a list update can keep
	# Summit in curl_easy_cleanup at quit, including during PGO training.
	if [[ $SDK_NAME == x86_64-r1beta6 ]]; then
		grep -qx '#define CURL_USE_SOCK_NONBLOCK' lib/curl_setup.h \
			|| die "check the stock Haiku nonblocking socket workaround for this curl"
		sed -i '/^#define CURL_USE_SOCK_NONBLOCK$/d' lib/curl_setup.h
	fi
	# x86_64: nghttp2 and libpsl are the image's
	LDFLAGS="$LDFLAGS${SYSLIBS:+ -Wl,-rpath-link,$SYSLIBS/lib}" \
		ac --enable-websockets --enable-ech --enable-httpsrr --with-openssl="$P" --with-nghttp2 \
		--with-ngtcp2="$P" --with-nghttp3="$P" --with-zlib="$P" --with-libpsl --without-libssh2 \
		--without-brotli --without-zstd --without-libidn2 --disable-ldap --disable-manual \
		--disable-docs --with-ca-bundle="$CA_BUNDLE" --without-ca-path LIBS=-lnetwork
	local feature
	for feature in USE_ECH USE_HTTPSRR USE_NGTCP2 USE_NGHTTP2; do
		grep -q "^#define $feature 1" lib/curl_config.h || die "curl without $feature"
	done
	rm -f "$P/bin/curl" "$P/bin/wcurl"
}

if [[ -z $SYSLIBS ]]; then
	ORDER=(zlib openssl nghttp2 libpsl sqlite libxml2 libxslt libjpeg-turbo libpng libwebp
		lcms2 brotli woff2 libzip icu freetype expat fontconfig harfbuzz libepoxy dav1d libavif
		highway libjxl dawn)
else
	ORDER=(zlib system libzip icu libepoxy highway libjxl dawn)
fi
# Last: nothing above links them, so a new OpenSSL or curl rebuilds only these.
ORDER+=(openssl4 nghttp3 ngtcp2 libcurl)
# What a release without HaikuPorts lacks (arm64 Haiku): before curl, the CA
# bundle it defaults to; Scintilla and Lexilla for the browser; the kits.
((OWN_CA == 0)) || ORDER=(cacert "${ORDER[@]}")
if [[ $SDK_NAME != "$ARCH" && ! -e $SYSROOT/boot/system/develop/lib/libscintilla.so ]]; then
	ORDER+=(scintilla lexilla)
fi
[[ -z ${COMPAT_LIBS:-} ]] || ORDER+=(compat)
# A prefix that still has the copies of the system's libraries the x86_64
# engine carried until 12 October 2026 starts again: CMake would find them
# there first.
if [[ -n $SYSLIBS ]] && ls "$P"/lib/libfontconfig.so* > /dev/null 2>&1; then
	note "removing the old prefix $P (it has the forks' builds of the system's libraries)"
	rm -rf "$P" "$W"/*.stamp
	mkdir -p "$P/lib/pkgconfig" "$P/include"
fi

chain=$(sha256sum "$UNWIND_SPECS" | cut -c1-16)
for name in "${ORDER[@]}"; do
	fn=r_${name//-/_}
	if [[ $name == zlib ]]; then
		FORK_COMMIT=sdk-$(sha256sum "$SYSROOT/boot/system/develop/headers/zlib.h" | cut -c1-16)
	elif [[ $name == openssl4 ]]; then
		FORK_COMMIT=own-$(printf '%s %s' "$OPENSSL4_URL" "$OPENSSL4_SHA256" | cat - "$OPENSSL4_PATCHES" \
			"$AIROS_CI/summit/patches/openssl-stock-haiku-armcap.patch" | sha256sum | cut -c1-16)
	elif [[ $name == libcurl ]]; then
		# the image's recipe and its patch
		FORK_COMMIT=own-$(cat "$AIROS_CI/deps/recipes/curl.sh" "$CURL_PATCH" | sha256sum | cut -c1-16)
	elif [[ $name == nghttp3 || $name == ngtcp2 ]]; then
		# the image's recipe: its version and tarball
		FORK_COMMIT=own-$(sha256sum < "$AIROS_CI/deps/recipes/${name#lib}.sh" | cut -c1-16)
	elif [[ $name == openssl ]] && ((OWN_OPENSSL)); then
		# the recipe's tarball and patches
		FORK_COMMIT=own-$(cat "$AIROS_CI/deps/recipes/openssl.sh" \
			"$AIROS_CI"/deps/recipes/patches/openssl-*.patchset \
			"$AIROS_CI/summit/patches/openssl-stock-haiku-armcap.patch" | sha256sum | cut -c1-16)
	elif [[ $name == openssl ]]; then
		# the image's OpenSSL, by content
		FORK_COMMIT=deps-$(cat "$DEPS"/lib/libssl.so.3 "$DEPS"/lib/libcrypto.so.3 \
			"$DEPS"/develop/lib/pkgconfig/openssl.pc | sha256sum | cut -c1-16)
	elif [[ $name == cacert ]]; then
		FORK_COMMIT=$CACERT_SHA256
	elif [[ $name == compat ]]; then
		FORK_COMMIT=sdk-$(cat "$COMPAT_LIBS"/*.so | sha256sum | cut -c1-16)
	elif [[ $name == system ]]; then
		# in the same order whatever the locale (people and CI share the stamps)
		FORK_COMMIT=sdk-$(cd "$SYSLIBS/develop/lib/pkgconfig" && ls | LC_ALL=C sort \
			| grep '\.pc$' | xargs cat | sha256sum | cut -c1-16)
	else
		FORK_COMMIT=$(fork_info "$name" commit)
	fi
	chain=$(printf '%s %s %s %s %s %s' "$chain" "$FORK_COMMIT" "$(declare -f "$fn" | sha256sum)" "$LINK" \
		"$HARDEN_C" "$HARDEN_LD" \
		| sha256sum | cut -c1-16)
	# The stock arm64 editor constructs BMenuItems. Drop cached builds
	# made with the nightly's newer menu ABI (summit#564).
	if [[ $name == scintilla ]]; then
		chain=$(printf '%s' "$chain" | cat - "$SYSROOT/boot/system/develop/headers/os/interface"/{Menu,MenuItem}.h \
			| sha256sum | cut -c1-16)
	fi
	if [[ ${FORCE:-0} != 1 && -f $W/$name.stamp && $(cat "$W/$name.stamp") == "$chain" ]]; then
		echo "== $name (up to date)"
		continue
	fi
	note "$name"
	src=$W/src/$name
	if [[ $name == dawn || $name == libjxl ]]; then
		# Dawn uses DEPS. libjxl uses the separately pinned libraries
		# above, with its tools and tests disabled.
		FORK_SUBMODULES=0 fork_checkout "$name" "$src"
	elif [[ $name != zlib && $name != system && $name != openssl && $name != cacert && $name != compat \
			&& $name != openssl4 && $name != nghttp3 && $name != ngtcp2 && $name != libcurl ]]; then
		fork_checkout "$name" "$src"
	fi
	mkdir -p "$src"
	# Not "( ... ) || die": bash ignores set -e inside a subshell that is
	# the left side of ||, and a failing step would go unnoticed.
	set +e
	( set -e; cd "$src"; "$fn" ) > "$W/$name.log" 2>&1
	status=$?
	set -e
	[[ $status == 0 ]] || { tail -40 "$W/$name.log"; die "$name failed (log: $W/$name.log)"; }
	echo "$chain" > "$W/$name.stamp"
done
# What went in, for the package's build record.
tarballs=("openssl4 $OPENSSL4_URL $OPENSSL4_SHA256")
for name in nghttp3 ngtcp2 libcurl; do
	tarballs+=("$(eval "$(grep -E '^(SOURCE_URL|SOURCE_SHA256)=' "$AIROS_CI/deps/recipes/${name#lib}.sh")"
		echo "$name $SOURCE_URL $SOURCE_SHA256")")
done
python3 - "$AIROS_CI/forks/forks.lock.json" "$P/forks.json" "${ORDER[@]}" -- "${tarballs[@]}" <<'EOF'
import json, sys
lock = json.load(open(sys.argv[1]))
args = sys.argv[3:]
names, tarballs = args[:args.index("--")], args[args.index("--") + 1:]
record = {n: {k: lock[n][k] for k in ("url", "branch", "commit")} for n in names if n in lock}
for line in tarballs:
    name, url, sha256 = line.split()
    record[name] = {"url": url, "sha256": sha256}
json.dump(record, open(sys.argv[2], "w"), indent=1)
EOF
note "Summit's libraries for $ARCH in $P"
