#!/usr/bin/env bash
# build-gl.sh
#
# The arm64 GL stack of the air/OS images, as tools/rock5-itx/mesa/build.py,
# build-application.py and tools/rpi4/mesa/build.sh make it, from the forks:
#   airos-works/mesa (airos-25.3.6: Mesa 25.3.6 + the Haiku Panfrost/Mali CSF,
#   quad-fill and V3D patches; airos-25.3.6-rpi4 for the Pi;
#   airos-25.3.6-asahi for Apple's M1), airos-works/libglvnd (airos-1.7.0),
#   airos-works/glu.
#
#   1. Mesa's host compilers (mesa_clc, vtn_bindgen2, panfrost_compile; and
#      asahi_clc for the M1), built natively with Ubuntu's LLVM 18, libclc
#      and SPIRV-LLVM-Translator;
#   2. libglvnd (libGL, libEGL, libGLESv2, libOpenGL, libGLdispatch and the
#      Haiku GL kit headers) into a GL sysroot;
#   3. Mesa five times: Panfrost (ROCK 5), V3D (Raspberry Pi 4 and 5), the
#      V3D Vulkan driver, asahi (Apple's M1, on the apple_agx driver) and its
#      Vulkan driver honeykrisp, with libwayland, Haiku's in-process Wayland
#      server (airos-works/wayland-server), the Khronos Vulkan loader,
#      vulkaninfo and vkcube for it (arm64 has no HaikuPorts packages of them);
#   4. GLU, the GLTeapot demo, GLInfo and Terminal's OpenGL renderer.
#
# Results:
#   $AIROS_ROOT/image-inputs/arm64/{lib,egl,demos,apps,add-ons}   ROCK 5 / EFI image
#   $AIROS_ROOT/image-inputs/rpi4/{lib,egl,demos,apps,add-ons}    Raspberry Pi 4 image
#   $AIROS_ROOT/image-inputs/arm64/apple-agx   the M1's asahi EGL vendor
#                                     (libEGL_mesa_asahi.so.0, 05_mesa_asahi.json)
#                                     and Vulkan (vulkan/: lib, icd.d, bin)
#                                     for the Haiku tree's Apple image
#                                     (AIROS_CI_APPLE_AGX); no CI image has it
#   $AIROS_ROOT/deps/arm64/boot/system               GL headers and libraries
#                                                     for app builds
#   $AIROS_ROOT/gl/arm64/boot/system                  the same as an overlay of
#                                                     the SDK sysroot (Summit)
# Refuses to build when Mesa's copy of the Mali CSF kernel ABI headers differs
# from the driver's in the Haiku tree the SDK was built from. The asahi Mesa
# is left out (with a warning, no image of CI's carries it) when its copy of
# apple_agx_haiku.h differs from the tree's.
set -euo pipefail
umask 002
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"
if [[ ${AIROS_LOCKED:-} != haiku-arm64 ]]; then
	exec env AIROS_LOCKED=haiku-arm64 flock "$AIROS_LOCKS/haiku-arm64.lock" "$0" "$@"
fi
export AIROS_ARCH=arm64
. "$AIROS_CI/lib/sdk.sh"
. "$AIROS_CI/lib/fork.sh"

W=$AIROS_WORK/gl
INPUTS=$AIROS_ROOT/image-inputs
mkdir -p "$W"
cd "$W"

note "sources"
fork_checkout mesa "$W/mesa";         MESA_COMMIT=$FORK_COMMIT
fork_checkout mesa-rpi4 "$W/mesa-rpi4"; RPI4_MESA_COMMIT=$FORK_COMMIT
fork_checkout libglvnd "$W/libglvnd"; GLVND_COMMIT=$FORK_COMMIT
fork_checkout glu "$W/glu";           GLU_COMMIT=$FORK_COMMIT
fork_checkout mesa-asahi "$W/mesa-asahi"; ASAHI_MESA_COMMIT=$FORK_COMMIT
MESA=$W/mesa

note "Mali CSF ABI"
abi=$MESA/src/panfrost/lib/kmod/haiku-abi
driver=$HAIKU_SOURCE/src/add-ons/kernel/drivers/graphics/mali_csf
for header in "$abi"/*.h; do
	cmp -s "$header" "$driver/$(basename "$header")" \
		|| die "Mesa's $(basename "$header") differs from the mali_csf driver's in $HAIKU_REVISION; update airos-works/mesa"
done
echo "Mesa and the mali_csf driver agree ($(ls "$abi"/*.h | wc -l) headers)"

note "apple_agx ABI"
# The M1's asahi Mesa talks to the apple_agx driver through its copy of the
# driver's interface (include/apple_agx_haiku.h, the same structures as
# Linux' asahi UAPI behind Haiku op codes). Built only when it is the tree's.
asahi=1
agx_header=$HAIKU_SOURCE/headers/private/graphics/apple_agx/apple_agx_haiku.h
if [[ ! -f $agx_header ]]; then
	echo "warning: $HAIKU_REVISION has no apple_agx driver: no asahi Mesa" >&2
	asahi=
elif ! cmp -s "$W/mesa-asahi/include/apple_agx_haiku.h" "$agx_header"; then
	echo "warning: Mesa's apple_agx_haiku.h differs from the driver's in $HAIKU_REVISION" \
		"(update airos-works/mesa airos-25.3.6-asahi): no asahi Mesa" >&2
	asahi=
else
	echo "Mesa and the apple_agx driver agree" \
		"(ABI $(awk '/define APPLE_AGX_HAIKU_ABI_VERSION/ { print $3 }' "$agx_header"))"
fi

note "host compilers"
# From Mesa before the V3D commit: that patch adds Haiku stand-ins for libdrm's
# xf86drm.h and libsync.h that a native Linux build must not see (the
# workstation built its host compilers from the tree without it too).
v3d_commit=$(git -C "$MESA" log --format=%H -1 --grep='V3D (Raspberry Pi 4) winsys')
host_base=${v3d_commit:+$v3d_commit~1}
host_base=$(git -C "$MESA" rev-parse "${host_base:-HEAD}")
HOST=$AIROS_ROOT/toolchain/mesa-host-${host_base:0:12}
if [[ ! -x $HOST/bin/mesa_clc ]]; then
	host_src=$W/mesa-host-src
	git -C "$MESA" worktree remove --force "$host_src" 2>/dev/null || rm -rf "$host_src"
	git -C "$MESA" worktree add -q --detach --force "$host_src" "$host_base"
	printf "[binaries]\nllvm-config = '/usr/lib/llvm-18/bin/llvm-config'\n" > "$W/native.ini"
	rm -rf "$W/host-build"
	env -u CC -u CXX meson setup "$W/host-build" "$host_src" --native-file "$W/native.ini" \
		--prefix="$HOST" --libdir=lib --buildtype=debugoptimized --wrap-mode=nofallback \
		'-Dplatforms=[]' '-Dvulkan-drivers=[]' -Dglx=disabled -Dgbm=disabled -Dgallium-va=disabled \
		-Dglvnd=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dvalgrind=disabled \
		-Dbuild-tests=false '-Dvideo-codecs=[]' '-Dgallium-drivers=[]' -Dtools=panfrost \
		-Degl=disabled -Dgles1=disabled -Dgles2=disabled -Dopengl=false -Dmesa-clc=enabled \
		-Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
		-Dllvm=enabled -Dshared-llvm=enabled '-Dstatic-libclc=[]' > "$W/host-configure.log"
	ninja -C "$W/host-build" -j"$JOBS" > "$W/host-build.log"
	ninja -C "$W/host-build" install > /dev/null
fi
export PATH="$HOST/bin:$PATH"
ls "$HOST/bin"
# asahi_clc (with its own mesa_clc and vtn_bindgen2) precompiles the asahi
# driver's OpenCL C library, libagx: from the asahi branch before its first
# asahi commit (the Haiku stand-ins of that commit are #include_next on
# Linux, but the host tools were tested without them).
if [[ -n $asahi ]]; then
	asahi_commit=$(git -C "$W/mesa-asahi" log --format=%H -1 \
		--grep='the asahi Gallium driver on the apple_agx kernel driver')
	asahi_base=${asahi_commit:+$asahi_commit~1}
	asahi_base=$(git -C "$W/mesa-asahi" rev-parse "${asahi_base:-HEAD}")
	ASAHI_HOST=$AIROS_ROOT/toolchain/mesa-host-asahi-${asahi_base:0:12}
	if [[ ! -x $ASAHI_HOST/bin/asahi_clc ]]; then
		host_src=$W/mesa-host-asahi-src
		git -C "$W/mesa-asahi" worktree remove --force "$host_src" 2>/dev/null || rm -rf "$host_src"
		git -C "$W/mesa-asahi" worktree add -q --detach --force "$host_src" "$asahi_base"
		printf "[binaries]\nllvm-config = '/usr/lib/llvm-18/bin/llvm-config'\n" > "$W/native.ini"
		rm -rf "$W/host-asahi-build"
		env -u CC -u CXX meson setup "$W/host-asahi-build" "$host_src" --native-file "$W/native.ini" \
			--prefix="$ASAHI_HOST" --libdir=lib --buildtype=debugoptimized --wrap-mode=nofallback \
			'-Dplatforms=[]' '-Dvulkan-drivers=[]' -Dglx=disabled -Dgbm=disabled -Dgallium-va=disabled \
			-Dglvnd=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dvalgrind=disabled \
			-Dbuild-tests=false '-Dvideo-codecs=[]' '-Dgallium-drivers=[]' -Dtools=asahi \
			-Degl=disabled -Dgles1=disabled -Dgles2=disabled -Dopengl=false -Dmesa-clc=enabled \
			-Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
			-Dllvm=enabled -Dshared-llvm=enabled '-Dstatic-libclc=[]' > "$W/host-asahi-configure.log"
		ninja -C "$W/host-asahi-build" -j"$JOBS" > "$W/host-asahi-build.log"
		ninja -C "$W/host-asahi-build" install > /dev/null
	fi
	ls "$ASAHI_HOST/bin"
fi

note "GL sysroot and cross file"
GLROOT=$W/sysroot
rm -rf "$GLROOT"
mkdir -p "$GLROOT"
cp -a "$SYSROOT/." "$GLROOT/"
system=$GLROOT/boot/system
# absolute links inside the sysroot point into it
while IFS= read -r -d '' link; do
	target=$(readlink "$link")
	[[ $target == /boot/system/* ]] && ln -sfn "$(realpath -m --relative-to="$(dirname "$link")" "$GLROOT$target")" "$link"
done < <(find "$system" -type l -print0)
pkgdirs="'$system/develop/lib/pkgconfig', '$system/lib/pkgconfig'"
cat > "$W/cross.ini" <<EOF
[binaries]
c = '${CROSS}gcc'
cpp = '${CROSS}g++'
ar = '${CROSS}ar'
strip = '${CROSS}strip'
pkg-config = '/usr/bin/pkg-config'

[host_machine]
system = 'haiku'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
needs_exe_wrapper = true
sys_root = '$GLROOT'
pkg_config_libdir = [$pkgdirs]

[built-in options]
c_args = ['--sysroot=$GLROOT']
cpp_args = ['--sysroot=$GLROOT']
c_link_args = ['--sysroot=$GLROOT', '-specs=$UNWIND_SPECS']
cpp_link_args = ['--sysroot=$GLROOT', '-specs=$UNWIND_SPECS']
EOF
cross() { env -u CC -u CXX -u CPPFLAGS -u CFLAGS -u CXXFLAGS -u LDFLAGS \
	PKG_CONFIG_LIBDIR="$system/develop/lib/pkgconfig:$system/lib/pkgconfig" \
	PKG_CONFIG_SYSROOT_DIR="$GLROOT" PKG_CONFIG_PATH= "$@"; }

note "libglvnd"
rm -rf "$W/glvnd-build" "$W/glvnd-install"
cross meson setup "$W/glvnd-build" "$W/libglvnd" --cross-file="$W/cross.ini" \
	--buildtype=debugoptimized --prefix=/boot/system --libdir=lib \
	--includedir=develop/headers/os/opengl --sysconfdir=settings --wrap-mode=nofallback \
	-Dx11=disabled -Dglx=disabled -Dhgl=true -Dgles1=false -Dgles2=true -Degl=true \
	> "$W/glvnd-configure.log"
cross ninja -C "$W/glvnd-build" -j"$JOBS" > "$W/glvnd-build.log"
DESTDIR=$W/glvnd-install cross meson install -C "$W/glvnd-build" --no-rebuild > /dev/null
glvnd=$W/glvnd-install/boot/system
cp -a "$glvnd/." "$system/"
headers=$system/develop/headers
mv "$headers/os/opengl/OpenGLKit.h" "$headers/os/OpenGLKit.h"
mv "$headers/os/opengl/opengl/GLView.h" "$headers/os/opengl/GLView.h"
for name in libGL.so libEGL.so libOpenGL.so libGLESv2.so libGLdispatch.so; do
	ln -sfn "../../lib/$name" "$system/develop/lib/$name"
done

mesa_build() { # mesa_build DIR OPTIONS...
	local dir=$1
	shift
	# Configured afresh only when Mesa, the cross files or the options changed;
	# otherwise ninja brings the build up to date.
	local key arg files=("$W/cross.ini")
	for arg; do [[ $arg != --cross-file=* ]] || files+=("${arg#--cross-file=}"); done
	key=$(printf '%s\n' "$MESA_COMMIT" "$@" | cat - "${files[@]}" | sha256sum | cut -c1-16)
	if [[ ! -f $dir/build.ninja || $(cat "$dir.key" 2>/dev/null) != "$key" ]]; then
		rm -rf "$dir"
		cross meson setup "$dir" "$MESA" --cross-file="$W/cross.ini" --prefix=/boot/system \
			--libdir=lib --buildtype=debugoptimized --wrap-mode=nofallback "$@" > "$dir.configure.log" \
			|| { tail -30 "$dir.configure.log"; die "configure $(basename "$dir") failed"; }
		echo "$key" > "$dir.key"
	fi
	cross ninja -C "$dir" -j"$JOBS" > "$dir.build.log" \
		|| { grep -m5 -B2 -A8 'error' "$dir.build.log"; die "build $(basename "$dir") failed"; }
}

note "Mesa: Panfrost (ROCK 5)"
# The options build.py pins in tools/rock5-itx/mesa/sources.json.
mapfile -t panfrost_options < <(python3 - "$HAIKU_SOURCE/tools/rock5-itx/mesa/sources.json" <<'EOF'
import json, sys
for key, value in json.load(open(sys.argv[1]))["mesa_options"].items():
    if isinstance(value, list):
        value = ",".join(value) if value else "[]"
    elif isinstance(value, bool):
        value = str(value).lower()
    print(f"-D{key}={value}")
EOF
)
mesa_build "$W/mesa-panfrost" "${panfrost_options[@]}"

common_v3d=(-Dplatforms=haiku -Dexpat=disabled -Dgallium-va=disabled -Dshader-cache=disabled
	-Dgles1=disabled -Dgbm=disabled -Dglx=disabled -Dllvm=disabled -Dvalgrind=disabled
	-Dbuild-tests=false '-Dtools=[]' -Dzstd=disabled -Dzlib=disabled -Dxmlconfig=disabled
	-Dmesa-clc=system -Dprecomp-compiler=system -Dspirv-tools=disabled)
# V3D and V3DV run only on the Pis (V3D 4.2 on the Pi 4, 7.1 on the Pi 5; Mesa
# builds both): tuned for the Pi 4's Cortex-A72 with inline atomics, like the
# rest of the Pi image (haiku: SetCPUProfile arm64 : rpi4,
# docs/rpi4/CPU-TUNING.md), which the Pi 5's Cortex-A76 runs as well. libgcc's outlined atomic helpers never take their
# LSE path on Haiku, and the A72 has no LSE. A later cross file's options
# replace the base file's, so this one repeats the sysroot.
rpi4_cpu=$(printf "'%s', " "--sysroot=$GLROOT" -mtune=cortex-a72 -mno-outline-atomics)
cat > "$W/rpi4-cpu.ini" <<EOF
[built-in options]
c_args = [${rpi4_cpu%, }]
cpp_args = [${rpi4_cpu%, }]
EOF
common_v3d+=(--cross-file="$W/rpi4-cpu.ini")
# The OpenGL driver keeps compiled shaders on disk (64 MB, zlib), as
# tools/rpi4/mesa/build.sh does: a program's shaders compile once, not at every
# launch. The bootstrap zlib.pc names its /packages location, absent here.
cat > "$system/develop/lib/pkgconfig/zlib.pc" <<'EOF'
prefix=/boot/system
libdir=${prefix}/develop/lib
includedir=${prefix}/develop/headers
Name: zlib
Description: zlib compression library
Version: 1.2.13
Libs: -L${libdir} -lz
Cflags: -I${includedir}
EOF
# The Pi's drivers come from mesa-rpi4: airos-25.3.6 plus haiku's
# tools/rpi4/mesa series (cached textures, GPU readback, window presentation,
# buffer cache bounds), which also changes the Haiku EGL present path that
# Panfrost shares, so the ROCK 5 keeps airos-25.3.6.
PANFROST_MESA=$MESA PANFROST_MESA_COMMIT=$MESA_COMMIT
MESA=$W/mesa-rpi4 MESA_COMMIT=$RPI4_MESA_COMMIT
note "Mesa: V3D (Raspberry Pi 4 and 5)"
mesa_build "$W/mesa-v3d" "${common_v3d[@]}" -Dgallium-drivers=v3d,softpipe '-Dvulkan-drivers=[]' \
	-Dgles2=enabled -Dopengl=true -Degl=enabled -Dglvnd=enabled \
	-Dshader-cache=enabled -Dshader-cache-max-size=64M -Dzlib=enabled
note "Mesa: V3D Vulkan (Raspberry Pi 4 and 5)"
mesa_build "$W/mesa-v3dv" "${common_v3d[@]}" '-Dgallium-drivers=[]' -Dvulkan-drivers=broadcom \
	-Dgles2=disabled -Dopengl=false -Degl=disabled -Dglvnd=disabled
MESA=$PANFROST_MESA MESA_COMMIT=$PANFROST_MESA_COMMIT
# Apple's M1 (the G13G GPU of the iMac): the asahi Gallium driver on the
# apple_agx kernel driver, as an EGL vendor of its own that offers a display
# only where the driver's device answers (softpipe after it, as the
# fallback inside the library), with its own host tools first in PATH.
if [[ -n $asahi ]]; then
	note "Mesa: asahi (Apple M1)"
	MESA=$W/mesa-asahi MESA_COMMIT=$ASAHI_MESA_COMMIT PATH="$ASAHI_HOST/bin:$PATH" \
		mesa_build "$W/mesa-asahi-build" -Dplatforms=haiku -Dexpat=disabled \
		-Dgallium-drivers=asahi,softpipe -Dgallium-va=disabled '-Dvulkan-drivers=[]' \
		-Dshader-cache=enabled -Dshader-cache-max-size=64M -Dgles1=disabled -Dgles2=enabled \
		-Dopengl=true -Dgbm=disabled -Dglx=disabled -Degl=enabled -Dglvnd=enabled \
		-Dllvm=disabled -Dvalgrind=disabled -Dbuild-tests=false '-Dtools=[]' -Dzstd=disabled \
		-Dzlib=enabled -Dxmlconfig=disabled -Dmesa-clc=system -Dprecomp-compiler=system \
		-Dspirv-tools=disabled
fi

# Vulkan on the M1: honeykrisp (Mesa's asahi Vulkan driver) on apple_agx,
# with windows through Mesa's Wayland WSI and Haiku's in-process Wayland
# server, as RADV and NVK have them on x86_64. arm64 has no HaikuPorts
# Wayland and no Vulkan loader, so they are built here from their sources,
# as HaikuPorts builds them for x86_64: libwayland (X547/wayland, with
# air/OS's disconnect call: recipes/patches/wayland-1.21.0-ips-disconnect.patch),
# the in-process server (airos-works/wayland-server), Khronos' loader (with
# HaikuPorts' patches) and vulkaninfo and vkcube (Vulkan-Tools). They are
# installed into the GL sysroot for the builds after them.
if [[ -n $asahi ]]; then
	note "Vulkan for the M1: Wayland, the Vulkan loader, honeykrisp"
	VK=$W/vulkan
	rm -rf "$VK"
	mkdir -p "$VK/src" "$VK/install"
	vk_install=$VK/install/boot/system
	PATCHES=$AIROS_CI/deps/recipes/patches
	vk_fetch() { # vk_fetch URL SHA256 NAME: the cached, checked download's path
		local file=$AIROS_CACHE/tarballs/${2:0:16}-$3
		mkdir -p "$AIROS_CACHE/tarballs"
		if [[ ! -f $file ]] || ! echo "$2  $file" | sha256sum -c --quiet; then
			curl -fsSL --retry 3 -o "$file.part" "$1" || die "cannot download $1"
			echo "$2  $file.part" | sha256sum -c --quiet || die "$1: checksum mismatch"
			mv "$file.part" "$file"
		fi
		echo "$file"
	}
	vk_source() { # vk_source URL SHA256 NAME: unpacked into $VK/src/NAME
		mkdir -p "$VK/src/$3"
		tar -xf "$(vk_fetch "$1" "$2" "$3.tar")" -C "$VK/src/$3" --strip-components=1
	}
	# meson and CMake find the host's wayland-scanner themselves: no
	# PKG_CONFIG_* of the cross builds in their environment
	cross_wl() { env -u CC -u CXX -u CPPFLAGS -u CFLAGS -u CXXFLAGS -u LDFLAGS \
		-u PKG_CONFIG_LIBDIR -u PKG_CONFIG_SYSROOT_DIR -u PKG_CONFIG_PATH "$@"; }
	. "$AIROS_CI/lib/wayland-scanner.sh"
	exec {scanner_lock}>"$AIROS_LOCKS/wayland-scanner.lock"
	flock "$scanner_lock"
	host_wayland_scanner "$W"
	flock -u "$scanner_lock"
	printf "[built-in options]\npkg_config_path = ['%s']\n" "$HOSTPC" > "$W/wayland-native.ini"
	scanner=$(PKG_CONFIG_PATH=$HOSTPC pkg-config --variable=wayland_scanner wayland-scanner)
	# CMake's pkg-config puts the sysroot in front of it
	mkdir -p "$GLROOT$(dirname "$scanner")"
	ln -sfn "$scanner" "$GLROOT$scanner"

	# libwayland's libffi: deps/build-deps.sh arm64 libffi (the image has it)
	[[ -f $DEPS/develop/headers/ffi.h && -e $DEPS/lib/libffi.so.8 ]] \
		|| die "no libffi in $DEPS (deps/build-deps.sh arm64 libffi)"
	cp -a "$DEPS"/lib/libffi.so* "$system/lib/"
	cp "$DEPS"/develop/headers/ffi.h "$DEPS"/develop/headers/ffitarget.h "$system/develop/headers/"
	cp "$DEPS/develop/lib/pkgconfig/libffi.pc" "$system/develop/lib/pkgconfig/"
	ln -sfn ../../lib/libffi.so.8 "$system/develop/lib/libffi.so"
	vk_source "https://github.com/X547/wayland/archive/$WAYLAND_REV.tar.gz" "$WAYLAND_SHA256" wayland
	patch -d "$VK/src/wayland" -p1 -s < "$PATCHES/wayland-1.21.0-ips-disconnect.patch"
	cross_wl meson setup "$VK/wayland-build" "$VK/src/wayland" --cross-file="$W/cross.ini" \
		--native-file="$W/wayland-native.ini" --prefix=/boot/system --libdir=lib \
		--includedir=develop/headers --datadir=data --buildtype=release \
		-Ddocumentation=false -Dtests=false -Dscanner=false -Ddtd_validation=false \
		> "$VK/wayland-configure.log" 2>&1 || { tail -20 "$VK/wayland-configure.log"; die "wayland configure failed"; }
	cross_wl ninja -C "$VK/wayland-build" -j"$JOBS" > "$VK/wayland-build.log" 2>&1 \
		|| { grep -m5 -A8 error "$VK/wayland-build.log"; die "wayland build failed"; }
	DESTDIR=$VK/install cross_wl meson install -C "$VK/wayland-build" --no-rebuild > /dev/null
	mkdir -p "$vk_install/data/wayland"
	cp "$VK/src/wayland/protocol/wayland.xml" "$VK/src/wayland/protocol/wayland.dtd" \
		"$vk_install/data/wayland/"
	vk_source https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/1.49/downloads/wayland-protocols-1.49.tar.xz \
		ec4c8f74942d6dff7ace8b4ce4764f0ef9ff618a935d974ea77edee2ad240b14 wayland-protocols-1.49
	cross_wl meson setup "$VK/protocols-build" "$VK/src/wayland-protocols-1.49" \
		--cross-file="$W/cross.ini" --native-file="$W/wayland-native.ini" --prefix=/boot/system \
		--datadir=data -Dtests=false > "$VK/protocols-configure.log" 2>&1 \
		|| { tail -20 "$VK/protocols-configure.log"; die "wayland-protocols configure failed"; }
	DESTDIR=$VK/install cross_wl meson install -C "$VK/protocols-build" > /dev/null
	mkdir -p "$vk_install/develop/lib/pkgconfig"
	mv "$vk_install/data/pkgconfig/wayland-protocols.pc" "$vk_install/develop/lib/pkgconfig/"
	cp -a "$vk_install/." "$system/"

	fork_checkout wayland-server "$VK/src/wayland-server"; WLS_COMMIT=$FORK_COMMIT
	cross_wl meson setup "$VK/wayland-server-build" "$VK/src/wayland-server" --cross-file="$W/cross.ini" \
		--native-file="$W/wayland-native.ini" --prefix=/boot/system --libdir=lib --buildtype=release \
		> "$VK/wayland-server-configure.log" 2>&1 \
		|| { tail -20 "$VK/wayland-server-configure.log"; die "wayland-server configure failed"; }
	cross_wl ninja -C "$VK/wayland-server-build" -j"$JOBS" > "$VK/wayland-server-build.log" 2>&1 \
		|| { grep -m5 -A8 error "$VK/wayland-server-build.log"; die "wayland-server build failed"; }
	DESTDIR=$VK/install cross_wl meson install -C "$VK/wayland-server-build" --no-rebuild > /dev/null

	cat > "$VK/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Haiku)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_SYSROOT $GLROOT)
set(CMAKE_C_COMPILER ${CROSS}gcc)
set(CMAKE_CXX_COMPILER ${CROSS}g++)
set(CMAKE_AR ${CROSS}ar)
set(CMAKE_STRIP ${CROSS}strip)
set(CMAKE_FIND_ROOT_PATH $GLROOT $system $system/develop)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(CMAKE_EXE_LINKER_FLAGS_INIT "-specs=$UNWIND_SPECS")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-specs=$UNWIND_SPECS")
EOF
	vk_cmake() { # vk_cmake NAME OPTIONS...: configure, build and install into the sysroot and $VK/install
		local name=$1
		shift
		cross_wl PKG_CONFIG_LIBDIR="$system/develop/lib/pkgconfig:$system/lib/pkgconfig:$HOSTPC" \
			PKG_CONFIG_SYSROOT_DIR="$GLROOT" cmake -S "$VK/src/$name" -B "$VK/$name-build" -G Ninja \
			-DCMAKE_TOOLCHAIN_FILE="$VK/toolchain.cmake" -DCMAKE_BUILD_TYPE=Release \
			-DCMAKE_INSTALL_PREFIX=/boot/system -DCMAKE_INSTALL_LIBDIR=lib \
			-DCMAKE_INSTALL_INCLUDEDIR=develop/headers -DCMAKE_INSTALL_DATADIR=data "$@" \
			> "$VK/$name-configure.log" 2>&1 || { tail -20 "$VK/$name-configure.log"; die "$name configure failed"; }
		# VK_PROGRAMS: only these programs, into bin (vkcubepp, C++ and
		# vulkan.hpp, knows no Haiku)
		cmake --build "$VK/$name-build" -j"$JOBS" ${VK_PROGRAMS:+--target $VK_PROGRAMS} \
			> "$VK/$name-build.log" 2>&1 \
			|| { grep -m5 -B2 -A8 -E 'error|FAILED' "$VK/$name-build.log"; die "$name build failed"; }
		if [[ -n ${VK_PROGRAMS:-} ]]; then
			local program
			mkdir -p "$vk_install/bin"
			for program in $VK_PROGRAMS; do
				find "$VK/$name-build" -type f -name "$program" -perm -u+x \
					-exec cp {} "$vk_install/bin/" \;
				[[ -x $vk_install/bin/$program ]] || die "$name: no $program built"
			done
			return
		fi
		DESTDIR=$GLROOT cmake --install "$VK/$name-build" > /dev/null
		DESTDIR=$VK/install cmake --install "$VK/$name-build" > /dev/null
	}
	VK_VERSION=1.4.367
	vk_source "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v$VK_VERSION.tar.gz" \
		0df7d58b5df617e0a6a17dec521af459206719f9c7cb12d05d09275597c16f70 Vulkan-Headers
	vk_cmake Vulkan-Headers
	vk_source "https://github.com/KhronosGroup/Vulkan-Loader/archive/refs/tags/v$VK_VERSION.tar.gz" \
		f70da1e3c63b55bae070dd44dfb9ca77523dba3781b6cb8aad3a1ceef4e902b7 Vulkan-Loader
	patch -d "$VK/src/Vulkan-Loader" -p1 -s < "$PATCHES/vulkan_loader-$VK_VERSION.patchset"
	vk_cmake Vulkan-Loader -DBUILD_WSI_XCB_SUPPORT=OFF -DBUILD_WSI_XLIB_SUPPORT=OFF \
		-DBUILD_WSI_WAYLAND_SUPPORT=ON -DVulkanHeaders_DIR="$system/share/cmake/VulkanHeaders"
	ln -sfn ../../lib/libvulkan.so "$system/develop/lib/libvulkan.so"
	vk_source "https://github.com/KhronosGroup/Vulkan-Tools/archive/refs/tags/v$VK_VERSION.tar.gz" \
		fcef91ae098b49dd1edc288e7056fc0b9fafe218470bbc79a88135d212988879 Vulkan-Tools
	patch -d "$VK/src/Vulkan-Tools" -p1 -s < "$PATCHES/vulkan_tools-$VK_VERSION-haiku.patch"
	VK_PROGRAMS="vulkaninfo vkcube" vk_cmake Vulkan-Tools -DBUILD_ICD=OFF -DBUILD_WSI_XCB_SUPPORT=OFF -DBUILD_WSI_XLIB_SUPPORT=OFF \
		-DBUILD_WSI_WAYLAND_SUPPORT=ON -DBUILD_WSI_DISPLAY_SUPPORT=OFF \
		-DCMAKE_C_FLAGS="-I$VK/src/Vulkan-Tools/cube/haiku" \
		-DVulkanHeaders_DIR="$system/share/cmake/VulkanHeaders" \
		-DVulkanLoader_DIR="$system/lib/cmake/VulkanLoader"

	# honeykrisp, apart from the GL library: a build with only the Wayland
	# platform (the GL library stays without libwayland-client)
	dir=$W/mesa-asahi-vk
	vk_options=(-Dplatforms=wayland '-Dgallium-drivers=[]' -Dgallium-va=disabled
		-Dvulkan-drivers=asahi -Dshader-cache=enabled -Dshader-cache-max-size=64M -Dgles1=disabled
		-Dgles2=disabled -Dopengl=false -Dgbm=disabled -Dglx=disabled -Degl=disabled -Dglvnd=disabled
		-Dllvm=disabled -Dvalgrind=disabled -Dbuild-tests=false '-Dtools=[]' -Dzstd=disabled
		-Dzlib=enabled -Dxmlconfig=disabled -Dexpat=disabled -Dmesa-clc=system
		-Dprecomp-compiler=system -Dspirv-tools=disabled -Ddisplay-info=disabled)
	key=$(printf '%s\n' "$ASAHI_MESA_COMMIT" "${vk_options[@]}" | cat - "$W/cross.ini" \
		"$W/wayland-native.ini" | sha256sum | cut -c1-16)
	if [[ ! -f $dir/build.ninja || $(cat "$dir.key" 2>/dev/null) != "$key" ]]; then
		rm -rf "$dir"
		PATH="$ASAHI_HOST/bin:$PATH" cross_wl meson setup "$dir" "$W/mesa-asahi" \
			--cross-file="$W/cross.ini" --native-file="$W/wayland-native.ini" --prefix=/boot/system \
			--libdir=lib --buildtype=debugoptimized --wrap-mode=nofallback "${vk_options[@]}" \
			> "$dir.configure.log" 2>&1 || { tail -30 "$dir.configure.log"; die "configure mesa-asahi-vk failed"; }
		echo "$key" > "$dir.key"
	fi
	PATH="$ASAHI_HOST/bin:$PATH" cross_wl ninja -C "$dir" -j"$JOBS" > "$dir.build.log" 2>&1 \
		|| { grep -m5 -B2 -A8 'error' "$dir.build.log"; die "build mesa-asahi-vk failed"; }
	rm -rf "$VK/mesa-install"
	DESTDIR=$VK/mesa-install cross_wl meson install -C "$dir" --no-rebuild > /dev/null
	honeykrisp=$VK/mesa-install/boot/system/lib/libvulkan_asahi.so
	[[ -f $honeykrisp ]] || die "no libvulkan_asahi.so installed"
	if ${CROSS}readelf -rW "$honeykrisp" | grep -q TLSDESC; then
		die "libvulkan_asahi.so has TLS descriptor relocations Haiku's loader cannot do"
	fi
fi

note "GLU and GLTeapot"
rm -rf "$W/glu-build" "$W/glu-install"
cross meson setup "$W/glu-build" "$W/glu" --cross-file="$W/cross.ini" --buildtype=debugoptimized \
	--prefix=/boot/system --libdir=lib --includedir=develop/headers/os/opengl --wrap-mode=nofallback \
	-Ddefault_library=shared -Dgl_provider=glvnd > "$W/glu-configure.log"
cross ninja -C "$W/glu-build" -j"$JOBS" > "$W/glu-build.log"
DESTDIR=$W/glu-install cross meson install -C "$W/glu-build" --no-rebuild > /dev/null
glu=$W/glu-install/boot/system
app=$HAIKU_SOURCE/src/apps/glteapot
${CROSS}g++ --sysroot="$GLROOT" -specs="$UNWIND_SPECS" -std=gnu++17 -O2 -Wall \
	-I"$headers/os/opengl" -I"$glu/develop/headers/os/opengl" \
	"$app"/{FPS,GLObject,ObjectView,error,TeapotWindow,TeapotApp}.cpp \
	-L"$glvnd/lib" -L"$glu/lib" -Wl,-rpath-link,"$system/lib" \
	-lbe -lgame -llocalestub -lsupc++ -lGLU -lGL -o "$W/GLTeapot"
"$TOOLS/rc/rc" -o "$W/GLTeapot.rsrc" "$app/GLTeapot.rdef"
${CROSS}strip --strip-debug "$W/GLTeapot"
"$TOOLS/xres" -o "$W/GLTeapot" "$W/GLTeapot.rsrc"
# GLInfo (renderer, version and extensions), as the ROCK 5 lab image had it
# (tools/rock5-itx/build-glinfo-package.sh).
app=$HAIKU_SOURCE/src/tests/kits/opengl/glinfo
rm -rf "$W/glinfo" && mkdir -p "$W/glinfo"
for source in "$app"/*.cpp; do
	${CROSS}g++ --sysroot="$GLROOT" -std=gnu++17 -O2 -fPIC -I"$HAIKU_SOURCE/headers/private/interface" \
		-I"$HAIKU_SOURCE/headers/libs/glut" -I"$headers/os/opengl" -I"$glu/develop/headers/os/opengl" \
		-c "$source" -o "$W/glinfo/$(basename "${source%.cpp}").o"
done
${CROSS}g++ --sysroot="$GLROOT" -specs="$UNWIND_SPECS" -std=gnu++17 -O2 "$W"/glinfo/*.o \
	"$system/develop/lib/libcolumnlistview.a" -L"$glvnd/lib" -L"$glu/lib" -Wl,-rpath-link,"$system/lib" \
	-lbe -ltranslation -llocalestub -lsupc++ -lGLU -lGL -o "$W/GLInfo"
"$TOOLS/rc/rc" -o "$W/GLInfo.rsrc" "$app/GLInfo.rdef"
${CROSS}strip --strip-debug "$W/GLInfo"
"$TOOLS/xres" -o "$W/GLInfo" "$W/GLInfo.rsrc"
# Terminal's OpenGL renderer. Haiku builds it with its mesa build feature, which
# arm64 has not (its GL stack is this one); Terminal loads it from
# system/non-packaged/add-ons/Terminal.
app=$HAIKU_SOURCE/src/apps/terminal
${CROSS}g++ --sysroot="$GLROOT" -specs="$UNWIND_SPECS" -std=gnu++17 -O2 -fPIC -shared \
	-I"$app/emulator" -I"$app/render" -I"$headers/os/opengl" "$app/render/opengl/GLRenderer.cpp" \
	-L"$glvnd/lib" -Wl,-rpath-link,"$system/lib" -lbe -lGL -o "$W/Terminal-OpenGL"
${CROSS}strip --strip-debug "$W/Terminal-OpenGL"

note "image inputs"
stage_target() { # stage_target TARGET EGL_LIBRARY VENDOR_FILE [extra libs...]
	local target=$1 out=$INPUTS/$1 egl=$2 vendor=$3
	shift 3
	rm -rf "$out/lib" "$out/egl" "$out/demos" "$out/apps" "$out/add-ons"
	mkdir -p "$out/lib" "$out/egl" "$out/demos" "$out/apps" "$out/add-ons/Terminal"
	cp "$egl" "$out/lib/libEGL_mesa.so.0"
	local name version
	for name in libEGL:1.1.0 libGLESv2:2.1.0 libGLdispatch:0.0.0 libOpenGL:0.0.0 libGL:1.0.0; do
		version=${name#*:}
		cp "$glvnd/lib/${name%%:*}.so.$version" "$out/lib/${name%%:*}.so.${version%%.*}"
	done
	cp "$(readlink -f "$glu/lib/libGLU.so.1")" "$out/lib/libGLU.so.1"
	[[ $# -eq 0 ]] || cp "$@" "$out/lib/"
	${CROSS}strip --strip-unneeded "$out"/lib/*
	printf '{\n  "file_format_version": "1.0.0",\n  "ICD": {\n    "library_path": "/boot/system/non-packaged/lib/libEGL_mesa.so.0"\n  }\n}\n' \
		> "$out/egl/$vendor"
	# where x86_64's haiku package has them (images/build-image.sh)
	cp "$W/GLTeapot" "$out/demos/"
	cp "$W/GLInfo" "$out/apps/"
	cp "$W/Terminal-OpenGL" "$out/add-ons/Terminal/"
	printf 'mesa %s\nlibglvnd %s\nglu %s\nhaiku %s\n' "$MESA_COMMIT" "$GLVND_COMMIT" "$GLU_COMMIT" \
		"$HAIKU_REVISION" > "$out/gl-sources.txt"
	echo "$target: $(ls "$out/lib" | tr '\n' ' ')"
}
stage_target arm64 "$W/mesa-panfrost/src/egl/libEGL_mesa.so.0.0.0" 10_mesa_panfrost.json
MESA_COMMIT=$RPI4_MESA_COMMIT stage_target rpi4 "$W/mesa-v3d/src/egl/libEGL_mesa.so.0.0.0" 10_mesa.json \
	"$W/mesa-v3dv/src/broadcom/vulkan/libvulkan_broadcom.so"
# The M1's vendor for the Haiku tree's Apple image (tools/apple-silicon/
# UserBuildConfig: system/non-packaged/lib and egl_vendor.d, where libglvnd
# reads 05_ before the image's 10_mesa_*.json).
rm -rf "$INPUTS/arm64/apple-agx"
if [[ -n $asahi ]]; then
	out=$INPUTS/arm64/apple-agx
	mkdir -p "$out"
	cp "$W/mesa-asahi-build/src/egl/libEGL_mesa.so.0.0.0" "$out/libEGL_mesa_asahi.so.0"
	${CROSS}strip --strip-unneeded "$out/libEGL_mesa_asahi.so.0"
	printf '{\n  "file_format_version": "1.0.0",\n  "ICD": {\n    "library_path": "/boot/system/non-packaged/lib/libEGL_mesa_asahi.so.0"\n  }\n}\n' \
		> "$out/05_mesa_asahi.json"
	# Vulkan: the loader, honeykrisp and its manifest (where the loader looks
	# on Haiku, add-ons/vulkan/icd.d), Wayland for its windows, vulkaninfo and
	# vkcube; the image puts lib in system/non-packaged/lib. honeykrisp finds
	# no GPU where apple_agx's device does not answer.
	vkout=$out/vulkan
	mkdir -p "$vkout/lib" "$vkout/icd.d" "$vkout/bin"
	cp "$honeykrisp" "$vkout/lib/libvulkan_asahi.so"
	cp "$(readlink -f "$vk_install/lib/libvulkan.so.1")" "$vkout/lib/libvulkan.so.1"
	cp "$(readlink -f "$vk_install/lib/libwayland-client.so.0")" "$vkout/lib/libwayland-client.so.0"
	cp "$(readlink -f "$vk_install/lib/libwayland-server.so.0")" "$vkout/lib/libwayland-server.so.0"
	cp "$vk_install/lib/wayland-server-inproc.so" "$vkout/lib/"
	cp "$vk_install/bin/vulkaninfo" "$vk_install/bin/vkcube" "$vkout/bin/"
	${CROSS}strip --strip-unneeded "$vkout"/lib/*
	${CROSS}strip --strip-debug "$vkout"/bin/*
	manifest=$VK/mesa-install/boot/system/share/vulkan/icd.d/asahi_icd.aarch64.json
	grep -q '"/boot/system/lib/libvulkan_asahi.so"' "$manifest" \
		|| die "honeykrisp's manifest does not name /boot/system/lib/libvulkan_asahi.so"
	sed 's|/boot/system/lib/libvulkan_asahi.so|/boot/system/non-packaged/lib/libvulkan_asahi.so|' \
		"$manifest" > "$vkout/icd.d/asahi_icd.aarch64.json"
	printf 'mesa %s\nhaiku %s\nwayland %s\nwayland-server %s\nvulkan-loader %s\nvulkan-tools %s\n' \
		"$ASAHI_MESA_COMMIT" "$HAIKU_REVISION" "$WAYLAND_REV" "$WLS_COMMIT" "$VK_VERSION" "$VK_VERSION" \
		> "$out/sources.txt"
	echo "apple-agx: $(ls "$out" | tr '\n' ' ')"
	echo "apple-agx/vulkan: $(cd "$vkout" && find . -type f | sort | tr '\n' ' ')"
fi

note "GL development files for app builds"
cp -a "$glvnd/." "$DEPS/"
cp -a "$glu/." "$DEPS/"
mkdir -p "$DEPS/develop/headers/os"
cp "$headers/os/OpenGLKit.h" "$DEPS/develop/headers/os/"
cp "$headers/os/opengl/GLView.h" "$DEPS/develop/headers/os/opengl/"
note "GL SDK overlay"
# What the GL sysroot adds to the SDK's, in its layout: libglvnd and GLU with
# their headers and develop/lib links. summit/lib.sh lays it over its SDK
# snapshot, so the Summit engine finds EGL and GLES as on an installed system.
overlay=$W/gl-overlay/boot/system
rm -rf "$W/gl-overlay"
mkdir -p "$overlay/develop/lib"
cp -a "$glvnd/." "$overlay/"
cp -a "$glu/." "$overlay/"
mv "$overlay/develop/headers/os/opengl/OpenGLKit.h" "$overlay/develop/headers/os/OpenGLKit.h"
mv "$overlay/develop/headers/os/opengl/opengl/GLView.h" "$overlay/develop/headers/os/opengl/GLView.h"
rmdir "$overlay/develop/headers/os/opengl/opengl"
for name in libGL.so libEGL.so libOpenGL.so libGLESv2.so libGLdispatch.so libGLU.so; do
	ln -sfn "../../lib/$name" "$overlay/develop/lib/$name"
done
mkdir -p "$AIROS_ROOT/gl/arm64"
rsync -rlc --delete "$W/gl-overlay/" "$AIROS_ROOT/gl/arm64/"
echo "GL stack built from mesa ${MESA_COMMIT:0:12}, libglvnd ${GLVND_COMMIT:0:12}, glu ${GLU_COMMIT:0:12}${asahi:+, asahi ${ASAHI_MESA_COMMIT:0:12}}"
