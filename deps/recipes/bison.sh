# GNU Bison 3.8.2 for the arm64 system, as HaikuPorts builds it
# (sys-devel/bison/bison-3.8.2.recipe), from the release tarball HaikuPorts
# uses; no translations (arm64 has no libintl). Packaged as HaikuPorts'
# bison with its provides; m4 (cmd:m4) comes from the arm64 repository.
#
# Why: the arm64 repository's bison_bootstrap 3.8.2 carries the build
# machine's bison, an x86-64 Linux program (airos-works/haiku#342). The
# image gets this one instead (AIROS_CI_PACKAGES), as x86_64 images have
# HaikuPorts' bison, and images/package-repo.py then leaves the bootstrap
# one out of the repository. Nothing goes into DEPS.
VERSION=3.8.2
NO_PACKAGE=1
SOURCE_URL=https://ftp.gnu.org/gnu/bison/bison-3.8.2.tar.xz
SOURCE_SHA256=9bba0214ccf7f1079c5d59210045227bcf619519840ebfa80cd3849cff5a5bf2
fetch_source() {
	fetch_tarball "$SOURCE_URL" "$SOURCE_SHA256" \
		https://ftpmirror.gnu.org/bison/bison-3.8.2.tar.xz
}
build() {
	[[ $ARCH == arm64 ]] || die "bison is built for arm64 only (x86_64 has HaikuPorts' bison)"
	local pkg=$WORKDIR/bison/package
	rm -rf "$pkg"
	# M4 is where Haiku has it (/bin is /boot/system/bin); configure checks
	# the build machine's /bin/m4 under that name. The release's generated
	# parser, manual and pages stay: the cross-built bison cannot run here.
	M4=/bin/m4 configure_ac --mandir=$PREFIX/documentation/man \
		--infodir=$PREFIX/documentation/info \
		--docdir=$PREFIX/documentation/packages/bison --disable-nls \
		--libdir=$PREFIX/develop/lib
	make -j"$JOBS"
	make install DESTDIR="$pkg"
	mv "$pkg$PREFIX"/* "$pkg/"
	rm -rf "$pkg/boot" "$pkg/documentation/info/dir"
	${CROSS}strip "$pkg/bin/bison"
	[[ -f $pkg/bin/yacc && -f $pkg/develop/lib/liby.a && -d $pkg/data/bison/skeletons ]] \
		|| die "bison installed no yacc, liby.a or skeletons"
	${CROSS}readelf -h "$pkg/bin/bison" | grep -q 'Machine:.*AArch64' \
		|| die "bin/bison is not an AArch64 program"
	cat > "$pkg/.PackageInfo" <<INFO
name			bison
version			$VERSION-1
architecture	arm64
summary			"A yacc-compatible parser generator"
description		"GNU Bison $VERSION, a general-purpose parser generator that converts an annotated context-free grammar into an LALR(1) or GLR parser, upward compatible with Yacc. Built by air/OS CI from $SOURCE_URL (sha256 $SOURCE_SHA256) as HaikuPorts builds it."
packager		"air/OS CI"
vendor			"air/OS"
copyrights {
	"1992-2021 Free Software Foundation, Inc."
}
licenses {
	"GNU GPL v3"
}
urls {
	"https://www.gnu.org/software/bison/"
}
source-urls {
	"$SOURCE_URL"
}
provides {
	bison = $VERSION compat >= 2
	cmd:bison = $VERSION compat >= 2
	cmd:yacc
	devel:liby = $VERSION compat >= 2
}
requires {
	haiku >= r1~beta6
	cmd:m4
}
INFO
	system_package "$pkg"
}
