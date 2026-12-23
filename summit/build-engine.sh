#!/usr/bin/env bash
# summit/build-engine.sh ARCH SUMMIT_DIR (AIROS_TARGET=r1beta6: for stock
# Haiku R1/beta6, against that release's SDK, in trees of its own)
#
# Summit's WebKit engine for ARCH, from the Summit checkout SUMMIT_DIR:
#
#   source  upstream WebKit at the commit Summit pins (engine/sources.lock.json),
#           fetched from airos-works/WebKit, with Summit's Haiku port
#           (engine/patches/0001-haiku-port.patch) and its arm64 changes
#           (engine/arm64/patches/webkit-arm64-haiku.patch: arm64 code, and a
#           path without Skia; neither changes an x86_64 build)
#   config  Summit's GL + WebRTC engine (engine/arm64/rpi4-gl/init-cache-rtc.cmake)
#           with Skia, GL compositing, WebGL and asynchronous scrolling, as
#           the Raspberry Pi's engine is built (haiku: docs/rpi4/SUMMIT.md),
#           and smooth scrolling
#   libs    summit/build-deps.sh's prefix and the backtrace() shim of
#           engine/arm64/execinfo; FFmpeg's public headers at the version
#           Summit pins (tools/prepare-ffmpeg-headers.py)
#
# The source tree ($AIROS_SRC/webkit-SDK_NAME; sparse: no LayoutTests, JSTests,
# PerformanceTests, ManualTests or Websites) and the build directory
# ($AIROS_BUILD/webkit-SDK_NAME) persist. The patched tree is a commit made in a
# scratch index, and checking it out rewrites only the files that differ from
# the last build's, so ninja rebuilds only what the change reaches.
#
# Compiler: the SDK's GCC, or Clang and lld with ThinLTO where Summit's
# engine/pgo.json says "compiler": "clang" for this SDK (summit#776: +6 % in
# Speedometer 3.1 on the X399). The compiler belongs to the profile: GCC's
# counters and Clang's .profdata do not work for each other. The libraries
# (summit/build-deps.sh) and the browser stay with GCC; both use its libstdc++
# and libgcc_s.
#
# ENGINE_JOBS: compile jobs (default: one per 3.5 GB of the memory available
# when the build starts, at least 4, at most nproc; WebCore's unified sources
# take about 2 GB each, and the build server runs other builds, VMs and test
# sessions beside it: at one per 2.5 GB of all memory the kernel killed the
# runner service on 19 and 20 October, and at one per 3.5 GB of all memory
# three times on 23 October, beside a Node.js build and two VMs).
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

ARCH=${1:?usage: build-engine.sh x86_64|arm64 SUMMIT_DIR}
SUMMIT_DIR=$(cd "${2:?usage: build-engine.sh x86_64|arm64 SUMMIT_DIR}" && pwd)
SDK_NAME=$(sdk_name "$ARCH")
if [[ ${AIROS_SUMMIT_LOCKED:-} != summit-$SDK_NAME ]]; then
	exec env AIROS_SUMMIT_LOCKED=summit-$SDK_NAME flock "$AIROS_LOCKS/summit-$SDK_NAME.lock" "$0" "$@"
fi
. "$AIROS_CI/summit/lib.sh"
. "$AIROS_CI/lib/fork.sh"
summit_sdk
. "$AIROS_CI/summit/hardening.sh"

P=$SUMMIT_ROOT/deps
TC=$SUMMIT_ROOT/toolchain.cmake
[[ -f $TC && -f $P/lib/pkgconfig/icu-uc.pc ]] || die "no Summit libraries for $SDK_NAME; run summit/build-deps.sh $ARCH"
SRC=$AIROS_SRC/webkit-$SDK_NAME
B=$AIROS_BUILD/webkit-$SDK_NAME
# The trees are shared by the build server's users (group airos, setgid
# directories): git works in the source tree whoever made it.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=$SRC
mem_gb=$(awk '/MemAvailable/ {print int($2 / 1048576)}' /proc/meminfo)
jobs=$(( mem_gb * 2 / 7 ))
(( jobs >= 4 )) || jobs=4
(( jobs <= $(nproc) )) || jobs=$(nproc)
JOBS=${ENGINE_JOBS:-$jobs}
summit_commit=$(git -C "$SUMMIT_DIR" rev-parse HEAD)

note "backtrace() shim"
# WebCore links libexecinfo; Haiku has no backtrace(). (x86_64 images have
# HaikuPorts' libexecinfo, and the engine links that: summit/lib.sh SYSLIBS.)
x=$SUMMIT_DIR/engine/arm64/execinfo
if [[ -z $SYSLIBS ]]; then
	${CROSS}gcc --sysroot="$SYSROOT" -O2 -fPIC $SUMMIT_HARDEN_CFLAGS -shared "$x/execinfo.c" \
		-o "$P/lib/libexecinfo.so.1.1.new" -Wl,-soname,libexecinfo.so.1 -Wl,--hash-style=both \
		-Wl,-Bsymbolic-functions $SUMMIT_HARDEN_LDFLAGS
	# replaced only when it changed, so the engine does not relink for nothing
	cmp -s "$P/lib/libexecinfo.so.1.1.new" "$P/lib/libexecinfo.so.1.1" \
		&& rm "$P/lib/libexecinfo.so.1.1.new" || mv "$P/lib/libexecinfo.so.1.1.new" "$P/lib/libexecinfo.so.1.1"
	ln -sfn libexecinfo.so.1.1 "$P/lib/libexecinfo.so.1"
	ln -sfn libexecinfo.so.1 "$P/lib/libexecinfo.so"
	cmp -s "$x/execinfo.h" "$P/include/execinfo.h" || cp "$x/execinfo.h" "$P/include/"
else
	rm -f "$P"/lib/libexecinfo.so* "$P/include/execinfo.h"
fi

note "source"
base=$(json "$SUMMIT_DIR/engine/sources.lock.json" 'd["upstream"]["commit"]')
patches=("$SUMMIT_DIR/engine/patches/0001-haiku-port.patch"
	"$SUMMIT_DIR/engine/arm64/patches/webkit-arm64-haiku.patch")
url=$(fork_info webkit url)
if [[ ! -d $SRC/.git ]]; then
	rm -rf "$SRC"
	git init -q "$SRC"
	git -C "$SRC" remote add origin "$url"
	git -C "$SRC" config remote.origin.promisor true
	git -C "$SRC" config remote.origin.partialclonefilter blob:none
	git -C "$SRC" config core.sparseCheckout true
	printf '/*\n!/LayoutTests/\n!/JSTests/\n!/PerformanceTests/\n!/ManualTests/\n!/Websites/\n' \
		> "$SRC/.git/info/sparse-checkout"
fi
git -C "$SRC" cat-file -e "$base^{commit}" 2>/dev/null \
	|| git -C "$SRC" fetch -q --depth=1 --filter=blob:none origin "$base"
key=$( { echo "$base"; cat "${patches[@]}"; } | sha256sum | cut -c1-16)
ref=refs/airos/summit-$key
if ! patched=$(git -C "$SRC" rev-parse -q --verify "$ref^{commit}"); then
	# The base versions of the patched files, in one fetch (git apply --cached
	# would otherwise fetch them one at a time).
	python3 - "$SRC" "$base" "${patches[@]}" <<'EOF' | git -C "$SRC" -c fetch.negotiationAlgorithm=noop \
			fetch -q --no-tags --no-write-fetch-head --filter=blob:none origin --stdin
import re, subprocess, sys
src, base, patches = sys.argv[1], sys.argv[2], sys.argv[3:]
paths = set()
for patch in patches:
    for m in re.finditer(rb"(?m)^--- a/(.+?)\t?$", open(patch, "rb").read()):
        paths.add(m.group(1).decode())
out = subprocess.run(["git", "-C", src, "ls-tree", "-r", "-z", base, "--", *sorted(paths)],
                     check=True, stdout=subprocess.PIPE).stdout
print("\n".join(e.split(b"\t")[0].split()[2].decode() for e in out.split(b"\0") if e))
EOF
	index=$(mktemp "$AIROS_WORK/webkit-index-XXXXXX")
	GIT_INDEX_FILE=$index git -C "$SRC" read-tree "$base"
	for patch in "${patches[@]}"; do
		GIT_INDEX_FILE=$index git -C "$SRC" apply --cached --whitespace=nowarn "$patch" \
			|| die "$(basename "$patch") does not apply to WebKit ${base:0:12}"
	done
	# --missing-ok: a partial clone would otherwise fetch every blob it lacks, one by one
	tree=$(GIT_INDEX_FILE=$index git -C "$SRC" write-tree --missing-ok)
	rm -f "$index"
	patched=$(GIT_AUTHOR_NAME="air/OS CI" GIT_AUTHOR_EMAIL=ci@airos.invalid \
		GIT_COMMITTER_NAME="air/OS CI" GIT_COMMITTER_EMAIL=ci@airos.invalid \
		git -C "$SRC" commit-tree "$tree" -p "$base" \
		-m "Summit engine: WebKit ${base:0:12} with Summit ${summit_commit:0:12}'s patches")
	git -C "$SRC" update-ref "$ref" "$patched"
fi
git -C "$SRC" checkout -q -f --detach "$patched"
# keep the last three patched trees
git -C "$SRC" for-each-ref --sort=-committerdate --format='%(refname)' refs/airos/ | tail -n +4 \
	| xargs -r -n1 git -C "$SRC" update-ref -d
# The airos-works/WebKit branch is the published copy of this tree.
fork_tree=$(git -C "$SRC" rev-parse -q --verify "$(fork_info webkit commit)^{tree}" 2>/dev/null || true)
if [[ -z $fork_tree ]]; then
	git -C "$SRC" fetch -q --depth=3 --filter=blob:none origin "$(fork_info webkit commit)" 2>/dev/null || true
	fork_tree=$(git -C "$SRC" rev-parse -q --verify "$(fork_info webkit commit)^{tree}" 2>/dev/null || true)
fi
if [[ $fork_tree == "$(git -C "$SRC" rev-parse "$patched^{tree}")" ]]; then
	echo "WebKit ${base:0:12} + Summit's patches = airos-works/WebKit $(fork_info webkit branch) $(fork_info webkit commit | cut -c1-12)"
else
	echo "warning: Summit ${summit_commit:0:12}'s engine patches differ from airos-works/WebKit $(fork_info webkit branch);" \
		"update it with forks/make-forks.py --only webkit --force (after moving the summit source ref)" >&2
fi

note "FFmpeg headers"
# The MPEG-TS parser calls FFmpeg's public API (the system's libavformat,
# checked at run time) and compiles against the headers Summit pins
# (engine/ffmpeg-headers.lock.json): no codec is built, only the headers.
ffmpeg=$SUMMIT_ROOT/ffmpeg-headers
python3 "$SUMMIT_DIR/tools/prepare-ffmpeg-headers.py" --cache "$AIROS_CACHE/ffmpeg-headers" \
	--prefix "$ffmpeg" > "$AIROS_WORK/ffmpeg-headers-$SDK_NAME.log" 2>&1 \
	|| { tail -20 "$AIROS_WORK/ffmpeg-headers-$SDK_NAME.log"; die "FFmpeg headers failed"; }
tail -1 "$AIROS_WORK/ffmpeg-headers-$SDK_NAME.log"

note "configure"
private=$SYSROOT/boot/system/develop/headers/private
export CPATH=$private/netservices:$private/libroot:$private/shared:$private/system:$private/system/arch
export PKG_CONFIG_LIBDIR=$P/lib/pkgconfig PKG_CONFIG_PATH= PKG_CONFIG_SYSROOT_DIR=
# CMake keeps what it found; when a library it found in the prefix or in the
# staged image libraries is gone (summit/build-deps.sh started the prefix
# again, as for the x86_64 engine linking the image's libraries) it would not
# look again: configure afresh.
stale_cache() {
	local file
	[[ -f $B/CMakeCache.txt ]] || return 1
	# x86_64: the image's headers on the include path, a toolchain flag that
	# CMake takes only when it configures afresh
	if [[ -n $SYSLIBS ]] && ! grep -q -- "-isystem $SYSLIBS/develop/headers" "$B/CMakeCache.txt"; then
		echo "the cached flags lack -isystem $SYSLIBS/develop/headers"
		return 0
	fi
	while read -r file; do
		[[ -e $file ]] || { echo "$file is gone"; return 0; }
	done < <(sed -n "s#^[A-Za-z0-9_-]*:\(FILEPATH\|PATH\)=\($SUMMIT_ROOT/.*\)#\2#p" "$B/CMakeCache.txt")
	return 1
}
# The compiler and the profile engine/pgo.json names for this SDK.
read -r COMPILER pgo_url pgo_sha < <(python3 - "$SUMMIT_DIR/engine/pgo.json" "$SDK_NAME" <<'PY'
import json, os, sys
path, sdk = sys.argv[1:3]
entry = json.load(open(path)).get(sdk, {}) if os.path.exists(path) else {}
print(entry.get("compiler", "gcc"), entry.get("url", ""), entry.get("sha256", ""))
PY
) || true
pgo=${pgo_url:-}
CLANG=${AIROS_CLANG:-20}
case $COMPILER in
	gcc) ;;
	clang)
		for tool in clang-$CLANG clang++-$CLANG ld.lld-$CLANG llvm-ar-$CLANG llvm-ranlib-$CLANG; do
			command -v "$tool" > /dev/null || die "engine/pgo.json asks for Clang, and this server has no $tool"
		done
		;;
	*) die "engine/pgo.json: unknown compiler $COMPILER for $SDK_NAME" ;;
esac
# Objects of the two compilers never mix (ThinLTO's are bitcode).
if [[ -f $B/CMakeCache.txt && $(cat "$B/compiler" 2>/dev/null || echo gcc) != "$COMPILER" ]]; then
	echo "the engine is built with $COMPILER now: starting $B again"
	rm -rf "$B"
fi
if stale_cache; then
	echo "configuring afresh"
	rm -f "$B/CMakeCache.txt"
fi
options=(-DUSE_HAIKU_GL_COMPOSITING=ON -DUSE_SKIA=ON -DENABLE_WEBGL=ON -DENABLE_ASYNC_SCROLLING=ON
	-DENABLE_SMOOTH_SCROLLING=ON
	-DHaikuFFmpeg_INCLUDE_DIR="$ffmpeg/include")
# WebTransport (Summit #176): ngtcp2 and nghttp3 of Summit's prefix, on its
# OpenSSL 4, which its curl uses too (summit/build-deps.sh r_ngtcp2), on
# every target.
options+=(-DHAIKU_QUIC_ROOT="$P/quic")
# OpenSSL and curl are found again at every configure: they moved from the
# image to Summit's prefix (OpenSSL 4 and its curl, summit#353), and a cached
# path would point at the image's.
options+=(-U "OPENSSL_*" -U "CURL_*" -U "PC_CURL_*")
# Profile-guided optimization: Summit's engine/pgo.json names, per SDK
# (x86_64, arm64, x86_64-r1beta6), a tarball of GCC counter files trained
# with an instrumented engine (SUMMIT_PROFILE_GENERATE) and its sha256. The
# counters are named by object path relative to the build directory, so
# they apply to this build; functions changed since the training are built
# as without a profile. Kept in $AIROS_CACHE/summit-pgo by checksum.
# Clear generation too when reusing a build directory for a release.
options+=(-DSUMMIT_PROFILE_GENERATE=)
pgo_dir=
pgo_info=null
note "Summit SDK $SDK_NAME: $HAIKU_REVISION ($HAIKU_SHA)"
if [[ -n $pgo ]]; then
	pgo_dir=$AIROS_CACHE/summit-pgo/$pgo_sha
	if [[ ! -f $pgo_dir/.complete ]]; then
		rm -rf "$pgo_dir" && mkdir -p "$pgo_dir"
		curl -fsSL "$pgo_url" -o "$pgo_dir.zst" || die "cannot fetch the PGO profile $pgo_url"
		echo "$pgo_sha  $pgo_dir.zst" | sha256sum -c --quiet - || die "PGO profile $pgo_url: wrong sha256"
		if [[ $COMPILER == clang ]]; then
			zstd -q -d "$pgo_dir.zst" -o "$pgo_dir/engine.profdata" || die "cannot unpack the PGO profile $pgo_url"
		else
			tar --zstd -xf "$pgo_dir.zst" -C "$pgo_dir" || die "cannot unpack the PGO profile $pgo_url"
		fi
		rm -f "$pgo_dir.zst"
		touch "$pgo_dir/.complete"
	fi
	if [[ $COMPILER == clang ]]; then
		note "PGO profile $(basename "$pgo_url"): sha256=$pgo_sha"
		pgo_info=$(printf '{"sha256": "%s"}' "$pgo_sha")
		options+=(-DSUMMIT_PROFILE_USE="$pgo_dir/engine.profdata")
	else
		pgo_count=$(find "$pgo_dir" -type f -name '*.gcda' | wc -l)
		note "PGO profile $(basename "$pgo_url"): sha256=$pgo_sha ($pgo_count counter files)"
		pgo_info=$(printf '{"sha256": "%s", "counter_files": %d}' "$pgo_sha" "$pgo_count")
		options+=(-DSUMMIT_PROFILE_USE="$pgo_dir")
	fi
else
	note "No PGO profile for $SDK_NAME"
	options+=(-DSUMMIT_PROFILE_USE=)
fi
# WebGPU (Summit #158): Dawn from summit/build-deps.sh, for the engines whose
# init cache turns ENABLE_WEBGPU on.
[[ ! -f $P/dawn/include/webgpu/webgpu_cpp.h ]] || options+=(-DDAWN_INSTALL_DIR="$P/dawn")
mkdir -p "$B"
echo "$COMPILER" > "$B/compiler"
if [[ $COMPILER == clang ]]; then
	# build-deps.sh's toolchain file with Clang in it: the SDK's GCC gives the
	# C++ library, the start files and libgcc_s (GCC needs the specs file for
	# the shared one, Clang links it for Haiku by itself).
	# ThinLTO as for Linux and Android (Summit's tools/linux/build-engine.sh):
	# lld generates the code, in parallel (about 30 GB from scratch with 16
	# jobs), its cache keeps that of unchanged modules, and functions the
	# profile never saw run lie apart from the hot ones.
	# Frame pointers, as GCC has them for Haiku: Summit's crash reports, the
	# Debugger and "profile" walk the stack by them.
	clang_tc=$B/toolchain-clang.cmake
	sed -e "s#^set(CMAKE_C_COMPILER .*#set(CMAKE_C_COMPILER $(command -v "clang-$CLANG"))#" \
		-e "s#^set(CMAKE_CXX_COMPILER .*#set(CMAKE_CXX_COMPILER $(command -v "clang++-$CLANG"))#" \
		-e "s#^set(CMAKE_AR .*#set(CMAKE_AR $(command -v "llvm-ar-$CLANG") CACHE FILEPATH \"\")#" \
		-e "s#^set(CMAKE_RANLIB .*#set(CMAKE_RANLIB $(command -v "llvm-ranlib-$CLANG") CACHE FILEPATH \"\")#" \
		-e "s#-specs=$UNWIND_SPECS#-fuse-ld=lld#" "$TC" > "$clang_tc.new"
	cat >> "$clang_tc.new" <<EOF
set(CMAKE_C_COMPILER_TARGET $TRIPLET)
set(CMAKE_CXX_COMPILER_TARGET $TRIPLET)
string(APPEND CMAKE_C_FLAGS_INIT " --gcc-toolchain=$SUMMIT_ROOT/cross-tools -fno-omit-frame-pointer -momit-leaf-frame-pointer")
string(APPEND CMAKE_CXX_FLAGS_INIT " --gcc-toolchain=$SUMMIT_ROOT/cross-tools -fno-omit-frame-pointer -momit-leaf-frame-pointer")
string(APPEND CMAKE_SHARED_LINKER_FLAGS_INIT " -Wl,--thinlto-jobs=16,--thinlto-cache-dir=$B/thinlto-cache")
string(APPEND CMAKE_SHARED_LINKER_FLAGS_INIT " -Wl,--thinlto-cache-policy=prune_after=168h:cache_size_bytes=20g")
string(APPEND CMAKE_SHARED_LINKER_FLAGS_INIT " -Wl,-mllvm,-split-machine-functions -Wl,-z,keep-text-section-prefix")
EOF
	! grep -q -e "-specs=" "$clang_tc.new" || die "$TC: Clang takes no specs file"
	cmp -s "$clang_tc.new" "$clang_tc" && rm "$clang_tc.new" || mv "$clang_tc.new" "$clang_tc"
	TC=$clang_tc
	options+=(-DLTO_MODE=thin)
fi
# Line tables (-g1) for crash reports: the packages are stripped, and
# apps/store-symbols.py keeps them per build. _FORTIFY_SOURCE where the SDK's
# libroot has the checking functions (summit/hardening.sh; the init cache
# adds the rest of the hardening). The init cache reads SUMMIT_DEBUG_LINES
# and SUMMIT_FORTIFY_SOURCE, so they go before -C.
cmake -DSUMMIT_DEBUG_LINES=ON -DSUMMIT_FORTIFY_SOURCE="$SUMMIT_FORTIFY_SOURCE" -S "$SRC" -B "$B" -G Ninja \
	-C "$SUMMIT_DIR/engine/arm64/rpi4-gl/init-cache-rtc.cmake" \
	-DCMAKE_TOOLCHAIN_FILE="$TC" -DCMAKE_BUILD_TYPE=Release "${options[@]}" > "$B/configure.log" 2>&1 \
	|| { tail -40 "$B/configure.log"; die "WebKit configure failed (log: $B/configure.log)"; }
grep -E "^-- (Enabled|  ENABLE_WEB_RTC|  USE_SKIA|  ENABLE_WEBGL )" "$B/configure.log" | head -10 || true
# How much of WebCore and JavaScriptCore the profile covers, by hot source
# group (Summit #280): a profile from another engine revision or SDK shows here.
[[ -z $pgo_dir || $COMPILER == clang ]] || python3 "$(dirname "$0")/pgo-coverage.py" "$B" "$pgo_dir" || note "PGO coverage unavailable"

note "build ($JOBS jobs)"
# One big engine build at a time on the host: each takes about all of its
# memory. A few steps (CMake rewrites some inputs on every configure) do not
# wait for another engine's build.
start=$SECONDS
lock=(flock "$AIROS_LOCKS/webkit-build.lock")
(( $(ninja -C "$B" -n 2>/dev/null | grep -c '^\[') > 100 )) || lock=()
if ! "${lock[@]}" nice -n 10 ninja -C "$B" -j"$JOBS" > "$B/build.log" 2>&1; then
	grep -m 5 -B 2 -A 12 -E "error:|FAILED:" "$B/build.log" | head -80
	die "WebKit build failed (log: $B/build.log)"
fi
echo "built in $(( (SECONDS - start) / 60 )) min: $(grep -c '^\[' "$B/build.log" || true) steps"
required=(lib/libWebKit.so.1 bin/WebProcess bin/NetworkProcess)
if grep -q '^ENABLE_GPU_PROCESS:BOOL=ON$' "$B/CMakeCache.txt"; then
	required+=(bin/GPUProcess)
fi
for file in "${required[@]}"; do
	[[ -e $B/$file ]] || die "the engine build has no $file"
done
cat > "$B/engine.json" <<EOF
{
 "webkit": {"repository": "$url", "base": "$base", "patched_tree": "$(git -C "$SRC" rev-parse "$patched^{tree}")"},
 "summit": "$summit_commit",
 "haiku": "$HAIKU_REVISION",
 "sdk": {"name": "$SDK_NAME", "haiku_sha": "$HAIKU_SHA"},
 "compiler": "$COMPILER",
 "pgo": $pgo_info,
 "target": "${AIROS_TARGET:-airos}",
 "arch": "$ARCH"
}
EOF
echo "ENGINE_DIR=$B" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
