# Source from the summit/ scripts after lib/env.sh, with ARCH set and the
# summit-SDK_NAME lock held.
#
# AIROS_TARGET (lib/env.sh): airos, or a Haiku release (r1beta6) for a build
# that runs on a stock Haiku installation. SDK_NAME (x86_64, x86_64-r1beta6)
# names the SDK and every tree of the target: $AIROS_ROOT/summit/SDK_NAME,
# $AIROS_SRC/webkit-SDK_NAME, $AIROS_BUILD/webkit-SDK_NAME, gl/SDK_NAME.
#
# summit_sdk: a snapshot of the SDK_NAME SDK (sysroot with the GL stack laid
# over it, cross compiler, unwinder specs) in $SUMMIT_ROOT, so the engine
# build, which takes hours, does not hold the SDK's lock that image builds
# take to update it. Files are copied by content (rsync -c, no times): a new
# Haiku revision rewrites only the headers that changed, and the engine's
# ninja rebuilds only what includes them.
# Sets ARCH, TRIPLET, CROSS, SYSROOT, UNWIND_SPECS, HAIKU_RELEASE (empty for
# air/OS), HAIKU_REVISION, HAIKU_SHA, COMPAT_LIBS (Haiku libraries the
# release's image lacks; empty for most) and DEPS (the GL stack and app libraries
# of deps/build-deps.sh; a release's sysroot), and puts the host rc and xres
# on PATH.
#
# SYSLIBS (x86_64): a boot/system tree with the libraries of the image the
# engine runs on, which it links rather than carrying copies of them
# (SUMMIT_SYSTEM_LIBS; summit/build-deps.sh then builds only ICU 78, libzip
# and libepoxy). A second, older copy in Summit's processes breaks the
# system's add-ons loaded into them: the Media Kit's FFmpeg reader loads
# libass, which needs the system's Fontconfig, and with the engine's
# Fontconfig 2.15 it did not load at all (no video). A Haiku release's SDK
# has these libraries in its sysroot; for air/OS, summit_sdk stages them from
# the packages the image is made of ($HAIKU_BUILD/download) into
# $SUMMIT_ROOT/system/boot/system (a root of its own, so CMake's Haiku search
# paths work there as in the sysroot). Empty for arm64, whose images have no HaikuPorts: the
# engine carries the airos-works forks' builds, as the images' airos_* packages.

SDK_NAME=$(sdk_name "$ARCH")
SUMMIT_ROOT=$AIROS_ROOT/summit/$SDK_NAME
SUMMIT_SYSTEM_LIBS=(brotli curl expat fontconfig freetype harfbuzz lcms libavif1.0 libexecinfo
	libjpeg_turbo libpng16 libpsl libwebp libxml2 libxslt nghttp2 openssl3 sqlite woff2)
if [[ $ARCH != x86_64 ]]; then
	SYSLIBS=
elif [[ $SDK_NAME == "$ARCH" ]]; then
	SYSLIBS=$SUMMIT_ROOT/system/boot/system
else
	SYSLIBS=$SUMMIT_ROOT/sysroot/boot/system
fi

# The pinned arm64 nightly added Unicode menu shortcuts and a BMenu
# SetFont override after beta6. Its libbe still exports the beta6 ABI, but
# older systems (including RenkusOS) cannot bind the new constructors or
# subclass vtables. Overlay just the two beta6 headers on Summit's private
# SDK snapshot, leaving the shared SDK intact (summit#564).
summit_menu_abi() {
	local interface=boot/system/develop/headers/os/interface
	local overlay=$SUMMIT_ROOT/menu-abi/$interface scratch=$SUMMIT_ROOT/menu-headers
	mkdir -p "$overlay" "$scratch"
	cp "$SYSROOT/$interface"/{Menu,MenuItem}.h "$scratch/"
	patch --forward --fuzz=0 -s -d "$scratch" -p1 < "$AIROS_CI/summit/patches/arm64-beta6-menus.patch"
	# The browser tracks these headers by mtime. Preserve unchanged files.
	rsync -c "$scratch"/{Menu,MenuItem}.h "$overlay/"
}

summit_sdk() {
	mkdir -p "$SUMMIT_ROOT"
	# The Summit build server has no SDKs of its own: it mirrors the main
	# build server's, under that server's lock (summit/sync-sdk.sh).
	[[ -z ${AIROS_SDK_FROM:-} ]] || "$AIROS_CI/summit/sync-sdk.sh" "$SDK_NAME"
	(
		flock -s 9
		[[ -f $AIROS_SDK/$SDK_NAME/env.sh ]] || die "no $SDK_NAME SDK; run sdk/build-sdk.sh $ARCH" \
			"(for a Haiku release: sdk/build-release-sdk.sh $ARCH ${AIROS_TARGET:-})"
		. "$AIROS_SDK/$SDK_NAME/env.sh"
		# with the GL stack (deps/build-gl.sh) laid over it
		local gl=() overlay=()
		[[ ! -d $AIROS_ROOT/gl/$SDK_NAME/boot ]] || gl=("$AIROS_ROOT/gl/$SDK_NAME/")
		if [[ $SDK_NAME == arm64-r1beta6 ]]; then
			summit_menu_abi
			overlay=("$SUMMIT_ROOT/menu-abi/")
		fi
		# rsync takes the first copy of a duplicate path, so menu-abi goes first.
		# group-writable, as the server's trees are (packages carry 0755)
		rsync -rlc --chmod=g+rwX --delete "${overlay[@]}" "$SYSROOT/" "${gl[@]}" "$SUMMIT_ROOT/sysroot/"
		rsync -rlc --chmod=g+rwX --delete "${CROSS%/bin/*}/" "$SUMMIT_ROOT/cross-tools/"
		cp "$UNWIND_SPECS" "$SUMMIT_ROOT/shared-unwinder.specs"
		# Haiku libraries the release's image lacks, which the engine
		# carries (arm64 Haiku: the Media Kit and Game Kit)
		if [[ -n ${COMPAT_LIBS:-} ]]; then
			rsync -rlc --chmod=g+rwX --delete "$COMPAT_LIBS/" "$SUMMIT_ROOT/compat/"
		else
			rm -rf "$SUMMIT_ROOT/compat"
		fi
		# The host rc and xres (WebKit's Haiku resources) with their libraries
		# (a release SDK has its own copies: HOST_TOOLS).
		local tools=$SUMMIT_ROOT/host-tools.new tool lib
		rm -rf "$tools"
		if [[ -n ${HOST_TOOLS:-} ]]; then
			cp -a "$HOST_TOOLS" "$tools"
		else
			mkdir -p "$tools/bin" "$tools/lib"
			cp -L "$TOOLS/rc/rc" "$TOOLS/xres" "$tools/bin/"
			for lib in $(ldd "$TOOLS/rc/rc" "$TOOLS/xres" | awk '$3 ~ /objects\/linux\/lib/ {print $3}' | sort -u); do
				cp -L "$lib" "$tools/lib/"
			done
			for tool in "$tools"/bin/*; do
				patchelf --set-rpath '$ORIGIN/../lib' "$tool"
			done
		fi
		rsync -rlc --delete "$tools/" "$SUMMIT_ROOT/host-tools/"
		rm -rf "$tools"
		# x86_64 air/OS: the image's libraries (SYSLIBS), by content too.
		if [[ $ARCH == x86_64 && $SDK_NAME == "$ARCH" ]]; then
			[[ -d $HAIKU_BUILD/download ]] || die "no $HAIKU_BUILD/download: the image's packages"
			local staged=$SUMMIT_ROOT/system.new log=$SUMMIT_ROOT/system.log
			rm -rf "$staged"
			python3 "$AIROS_CI/lib/stage-image-libs.py" "$TOOLS/package/package" "$HAIKU_BUILD/download" \
				"$SYSROOT/boot/system" "$staged/boot/system" "$ARCH" "${SUMMIT_SYSTEM_LIBS[@]}" > "$log" \
				|| { tail -20 "$log"; die "staging the image's libraries failed (log: $log)"; }
			chgrp -R -h "$(stat -c %G "$SUMMIT_ROOT")" "$staged"
			rsync -rlc --chmod=g+rwX --delete "$staged/" "$SUMMIT_ROOT/system/"
			rm -rf "$staged"
			tail -1 "$log"
		fi
		cat > "$SUMMIT_ROOT/sdk-env.sh" <<EOF
# snapshot of $AIROS_SDK/$SDK_NAME, made by summit/lib.sh
HAIKU_RELEASE=${HAIKU_RELEASE:-}
HAIKU_REVISION=$HAIKU_REVISION
HAIKU_SHA=$HAIKU_SHA
TRIPLET=$TRIPLET
CROSS=$SUMMIT_ROOT/cross-tools/bin/$TRIPLET-
SYSROOT=$SUMMIT_ROOT/sysroot
UNWIND_SPECS=$SUMMIT_ROOT/shared-unwinder.specs
COMPAT_LIBS=${COMPAT_LIBS:+$SUMMIT_ROOT/compat}
EOF
	) 9>"$AIROS_LOCKS/haiku-$SDK_NAME.lock"
	. "$SUMMIT_ROOT/sdk-env.sh"
	# A release has no air/OS dependency prefix: only its sysroot.
	if [[ $SDK_NAME == "$ARCH" ]]; then
		DEPS=${DEPS:-$AIROS_ROOT/deps/$ARCH/boot/system}
	else
		DEPS=${DEPS:-$SYSROOT/boot/system}
	fi
	export PATH="$SUMMIT_ROOT/host-tools/bin:$PATH"
	mkdir -p "$AIROS_WORK"
	echo "SDK $HAIKU_REVISION ($SDK_NAME), snapshot in $SUMMIT_ROOT"
}
