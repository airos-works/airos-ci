#!/usr/bin/env bash
# build-gl-private.sh [ARCH] (default x86_64; AIROS_TARGET=r1beta6: against the
# stock Haiku SDK of that target, for Summit's Haiku build; results then in
# gl/ARCH-r1beta6{,-mesa})
#
# The GL stack Summit's engine carries where the system has no EGL, as
# Summit's tools/mesa-vm builds it, from the forks: airos-works/libglvnd
# (airos-1.7.0) and airos-works/mesa (airos-25.3.6-x86_64: Mesa 25.3.6 with
# Summit's Haiku changes for drawing into a stock app_server), with EGL and
# OpenGL ES. Stock Haiku's Mesa has no EGL (and arm64 Haiku has no Mesa at
# all), so the summit_webkit packages for x86_64 and for stock Haiku carry
# this one privately and the engine points its processes at it.
#
#   x86_64  the Gallium drivers llvmpipe (HaikuPorts' LLVM 21), softpipe and
#           zink (HaikuPorts' Vulkan loader; a GPU with a Vulkan driver)
#   arm64   softpipe only (stock Haiku, AIROS_TARGET=r1beta6): HaikuPorts has
#           no arm64 LLVM or Vulkan loader. The engine paints without
#           compositing on softpipe (Summit 2652f5f); WebGL draws on it.
#           air/OS arm64 has the image's GL stack (deps/build-gl.sh).
#
# Results:
#   $AIROS_ROOT/gl/SDK_NAME/boot/system   libglvnd's headers and libraries, an
#                                       overlay of the SDK sysroot for the
#                                       engine build (summit/lib.sh)
#   $AIROS_ROOT/gl/SDK_NAME-mesa/lib      libglvnd and Mesa, for the package's
#                                       lib/summit-webkit/mesa/lib
#   $AIROS_ROOT/gl/SDK_NAME-mesa/haikuports.json   the HaikuPorts packages it
#                                       was built against (x86_64: llvm21_libs and
#                                       vulkan_loader are what it needs at run time)
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"
GL_ARCH=${1:-x86_64}
SDK_NAME=$(sdk_name "$GL_ARCH")
[[ $GL_ARCH == x86_64 || $SDK_NAME != "$GL_ARCH" ]] \
	|| die "air/OS $GL_ARCH has the image's GL stack (deps/build-gl.sh); this is for x86_64 and stock Haiku"
if [[ ${AIROS_LOCKED:-} != haiku-$SDK_NAME ]]; then
	exec env AIROS_LOCKED=haiku-$SDK_NAME flock "$AIROS_LOCKS/haiku-$SDK_NAME.lock" "$0" "$@"
fi
export AIROS_ARCH=$GL_ARCH
. "$AIROS_CI/lib/sdk.sh"
. "$AIROS_CI/lib/fork.sh"

W=$AIROS_WORK/gl-$SDK_NAME
OUT=$AIROS_ROOT/gl
mkdir -p "$W"
cd "$W"
# Haiku's runtime_loader implements only general-dynamic TLS (no TLSDESC) on
# x86_64; the arm64 GL stack of the images is built with the compiler's
# default, and so is this one.
case $ARCH in
	x86_64) TLS=-mtls-dialect=gnu CPU=x86_64 ;;
	arm64) TLS= CPU=aarch64 ;;
esac
# llvmpipe and zink need HaikuPorts' LLVM and Vulkan loader, which only
# x86_64 has.
LLVM=0
[[ $ARCH != x86_64 ]] || LLVM=1

note "sources"
fork_checkout mesa-x86_64 "$W/mesa"; MESA_COMMIT=$FORK_COMMIT
fork_checkout libglvnd "$W/libglvnd"; GLVND_COMMIT=$FORK_COMMIT

note "GL sysroot: the SDK's$( ((LLVM)) && echo ", HaikuPorts' LLVM 21 and Vulkan")"
GLROOT=$W/sysroot
system=$GLROOT/boot/system
rm -rf "$GLROOT"
mkdir -p "$GLROOT"
cp -a "$SYSROOT/." "$GLROOT/"
# Haiku libraries the image lacks (arm64 Haiku: the Game Kit, whose
# BDirectWindow libglvnd's Haiku GL kit links), from the SDK: to link
# against; summit_webkit carries them.
[[ -z ${COMPAT_LIBS:-} ]] || cp "$COMPAT_LIBS"/*.so "$system/develop/lib/"
if ((LLVM)); then
	AIROS_CACHE=$AIROS_CACHE AIROS_SDK=$AIROS_SDK "$AIROS_CI/deps/haikuports.py" stage --no-deps x86_64 \
		"$system" llvm21 llvm21_libs vulkan_loader vulkan_loader_devel vulkan_headers > /dev/null
	cp "$system/.haikuports.json" "$W/haikuports.json"
else
	echo '{}' > "$W/haikuports.json"
	# The bootstrap zlib.pc (arm64) names its /packages location, absent here
	# (as deps/build-gl.sh does).
	cat > "$system/develop/lib/pkgconfig/zlib.pc" <<'PC'
prefix=/boot/system
libdir=${prefix}/develop/lib
includedir=${prefix}/develop/headers
Name: zlib
Description: zlib compression library
Version: 1.2.13
Libs: -L${libdir} -lz
Cflags: -I${includedir}
PC
fi
# absolute links inside the sysroot point into it
while IFS= read -r -d '' link; do
	target=$(readlink "$link")
	[[ $target == /boot/system/* ]] && ln -sfn "$(realpath -m --relative-to="$(dirname "$link")" "$GLROOT$target")" "$link"
done < <(find "$system" -type l -print0)

if ((LLVM)); then

# llvm-config for the Haiku LLVM, which cannot run here: what Mesa's meson asks.
llvm_cmake=$system/lib/cmake/llvm/LLVMConfig.cmake
llvm_version=$(sed -n 's/^set(LLVM_PACKAGE_VERSION \(.*\))/\1/p' "$llvm_cmake")
[[ $llvm_version == 21.* ]] || die "HaikuPorts' llvm21 has LLVM $llvm_version"
components=$(sed -n '/^set(LLVM_AVAILABLE_LIBS/,/)/p' "$llvm_cmake" | tr ' ;\n' '\n\n\n' \
	| sed -n 's/^LLVM\([A-Za-z0-9]*\))\{0,1\}$/\1/p' | tr 'A-Z' 'a-z' | sort -u | tr '\n' ' ')
# and llvm-config's pseudo components (LLVM_DYLIB_COMPONENTS is "all")
components+="all all-targets engine native nativecodegen"
cat > "$W/llvm-config" <<EOF
#!/bin/sh
# llvm-config for HaikuPorts' LLVM $llvm_version in $system (made by build-gl-private.sh)
out=""
for arg; do
	case \$arg in
		--version) out="\$out $llvm_version" ;;
		--prefix) out="\$out $system" ;;
		--includedir) out="\$out $system/develop/headers" ;;
		--libdir) out="\$out $system/develop/lib" ;;
		--cppflags) out="\$out -I$system/develop/headers -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS" ;;
		--cflags) out="\$out -I$system/develop/headers -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS" ;;
		--cxxflags) out="\$out -I$system/develop/headers -std=c++17 -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS" ;;
		--ldflags) out="\$out -L$system/develop/lib" ;;
		--libs) out="\$out -lLLVM-21" ;;
		--libfiles) out="\$out $system/develop/lib/libLLVM-21.so" ;;
		--system-libs) ;;
		--shared-mode) out="\$out shared" ;;
		--has-rtti) out="\$out YES" ;;
		--assertion-mode) out="\$out OFF" ;;
		--build-mode) out="\$out Release" ;;
		--targets-built) out="\$out X86 AMDGPU NVPTX SPIRV" ;;
		--components) out="\$out $components" ;;
		--link-shared|--link-static|-*) ;;
		*) ;;
	esac
done
echo \$out
EOF
chmod 755 "$W/llvm-config"
"$W/llvm-config" --version --shared-mode
fi

tls_arg=${TLS:+", '$TLS'"}
cat > "$W/cross.ini" <<EOF
[binaries]
c = '${CROSS}gcc'
cpp = '${CROSS}g++'
ar = '${CROSS}ar'
strip = '${CROSS}strip'
pkg-config = '/usr/bin/pkg-config'
$( ((LLVM)) && echo "llvm-config = '$W/llvm-config'")

[host_machine]
system = 'haiku'
cpu_family = '$CPU'
cpu = '$CPU'
endian = 'little'

[properties]
needs_exe_wrapper = true
sys_root = '$GLROOT'
pkg_config_libdir = ['$system/develop/lib/pkgconfig', '$system/lib/pkgconfig']

[built-in options]
c_args = ['--sysroot=$GLROOT'$tls_arg]
cpp_args = ['--sysroot=$GLROOT'$tls_arg]
c_link_args = ['--sysroot=$GLROOT', '-specs=$UNWIND_SPECS']
cpp_link_args = ['--sysroot=$GLROOT', '-specs=$UNWIND_SPECS']
EOF
cross() { env -u CC -u CXX -u CPPFLAGS -u CFLAGS -u CXXFLAGS -u LDFLAGS \
	PKG_CONFIG_LIBDIR="$system/develop/lib/pkgconfig:$system/lib/pkgconfig" \
	PKG_CONFIG_SYSROOT_DIR="$GLROOT" PKG_CONFIG_PATH= "$@"; }

note "libglvnd"
rm -rf "$W/glvnd-build" "$W/glvnd-install"
cross meson setup "$W/glvnd-build" "$W/libglvnd" --cross-file="$W/cross.ini" \
	--buildtype=release --prefix=/boot/system --libdir=lib \
	--includedir=develop/headers/os/opengl --sysconfdir=settings --wrap-mode=nofallback \
	-Dx11=disabled -Dglx=disabled -Dhgl=true -Dgles1=false -Dgles2=true -Degl=true \
	> "$W/glvnd-configure.log" || { tail -30 "$W/glvnd-configure.log"; die "libglvnd configure failed"; }
cross ninja -C "$W/glvnd-build" -j"$JOBS" > "$W/glvnd-build.log" \
	|| { grep -m5 -A8 error "$W/glvnd-build.log"; die "libglvnd build failed"; }
DESTDIR=$W/glvnd-install cross meson install -C "$W/glvnd-build" --no-rebuild > /dev/null
glvnd=$W/glvnd-install/boot/system
# The SDK has HaikuPorts' Mesa headers, linked into os/opengl: libglvnd's
# directories replace those links.
(cd "$glvnd" && find . -mindepth 1 -type d) | while read -r dir; do
	[[ ! -L $system/$dir ]] || rm "$system/$dir"
done
cp -a "$glvnd/." "$system/"
headers=$system/develop/headers
mv "$headers/os/opengl/OpenGLKit.h" "$headers/os/OpenGLKit.h"
mv "$headers/os/opengl/opengl/GLView.h" "$headers/os/opengl/GLView.h"
for name in libGL.so libEGL.so libOpenGL.so libGLESv2.so libGLdispatch.so; do
	ln -sfn "../../lib/$name" "$system/develop/lib/$name"
done

if ((LLVM)); then
	drivers=softpipe,llvmpipe,zink llvm=(-Dllvm=enabled -Dshared-llvm=enabled)
else
	drivers=softpipe llvm=(-Dllvm=disabled)
fi
note "Mesa: ${drivers//,/, }"
# The options of Summit's tools/mesa-vm/guest-build.sh, with zink.
B=$W/mesa-build
key=$(printf '%s\n' "$MESA_COMMIT" "$GLVND_COMMIT" | cat - "$W/cross.ini" "$W/haikuports.json" | sha256sum | cut -c1-16)
if [[ ! -f $B/build.ninja || $(cat "$B.key" 2>/dev/null) != "$key" ]]; then
	rm -rf "$B"
	cross meson setup "$B" "$W/mesa" --cross-file="$W/cross.ini" --prefix=/boot/system \
		--libdir=lib --buildtype=release --wrap-mode=nofallback \
		-Dplatforms=haiku -Degl=enabled -Dglvnd=enabled -Dglx=disabled -Dgbm=disabled \
		-Dopengl=true -Dgles1=disabled -Dgles2=enabled \
		-Dgallium-drivers=$drivers '-Dvulkan-drivers=[]' \
		-Dgallium-va=disabled -Dgallium-rusticl=false "${llvm[@]}" \
		-Dshader-cache=enabled -Dxmlconfig=disabled -Dexpat=disabled -Dzstd=disabled -Dzlib=enabled \
		-Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dspirv-tools=disabled \
		-Dbuild-tests=false '-Dtools=[]' > "$B.configure.log" \
		|| { tail -40 "$B.configure.log"; die "Mesa configure failed (log: $B.configure.log)"; }
	echo "$key" > "$B.key"
fi
cross ninja -C "$B" -j"$JOBS" > "$B.build.log" \
	|| { grep -m5 -B2 -A8 'error' "$B.build.log"; die "Mesa build failed (log: $B.build.log)"; }
rm -rf "$W/mesa-install"
DESTDIR=$W/mesa-install cross meson install -C "$B" --no-rebuild > /dev/null
mesa=$W/mesa-install/boot/system
# Haiku's x86_64 loader cannot do TLS descriptors or the initial-exec model
# in libraries it loads late.
if [[ $ARCH == x86_64 ]] && ${CROSS}readelf -rW "$mesa"/lib/lib*.so* "$glvnd"/lib/lib*.so* 2>/dev/null \
		| grep -qE 'TLSDESC|R_X86_64_TPOFF'; then
	die "unsupported TLS relocations in the GL libraries"
fi

note "results"
# The engine build's overlay: libglvnd as installed.
overlay=$W/gl-overlay/boot/system
rm -rf "$W/gl-overlay"
mkdir -p "$overlay/develop/lib"
cp -a "$glvnd/." "$overlay/"
mv "$overlay/develop/headers/os/opengl/OpenGLKit.h" "$overlay/develop/headers/os/OpenGLKit.h"
mv "$overlay/develop/headers/os/opengl/opengl/GLView.h" "$overlay/develop/headers/os/opengl/GLView.h"
rmdir "$overlay/develop/headers/os/opengl/opengl"
for name in libGL.so libEGL.so libOpenGL.so libGLESv2.so libGLdispatch.so; do
	ln -sfn "../../lib/$name" "$overlay/develop/lib/$name"
done
mkdir -p "$OUT/$SDK_NAME"
rsync -rlc --chmod=g+rwX --delete "$W/gl-overlay/" "$OUT/$SDK_NAME/"
# The private Mesa for summit_webkit: every library libglvnd and Mesa install.
private=$W/private
rm -rf "$private"
mkdir -p "$private/lib"
cp -a "$glvnd"/lib/*.so* "$mesa"/lib/*.so* "$private/lib/"
${CROSS}strip --strip-unneeded "$private"/lib/*.so*
cp "$W/haikuports.json" "$private/haikuports.json"
printf 'mesa %s\nlibglvnd %s\nhaiku %s\n' "$MESA_COMMIT" "$GLVND_COMMIT" "$HAIKU_REVISION" > "$private/gl-sources.txt"
mkdir -p "$OUT/$SDK_NAME-mesa"
rsync -rlc --chmod=g+rwX --delete "$private/" "$OUT/$SDK_NAME-mesa/"
ls "$OUT/$SDK_NAME-mesa/lib"
echo "$SDK_NAME GL stack built from mesa ${MESA_COMMIT:0:12}, libglvnd ${GLVND_COMMIT:0:12} ($drivers${llvm_version:+; LLVM $llvm_version})"
