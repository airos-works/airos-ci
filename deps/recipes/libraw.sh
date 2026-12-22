# LibRaw 0.22.3, which Haiku's RAW translator decodes camera files with, for
# both architectures. The build system's HaikuPorts list pins 0.20.2 (2020),
# which does not know the cameras since; HaikuPorts' newest, libraw24 0.22.0,
# lacks the fixes for damaged files of 0.22.1 to 0.22.3. Each of these has an
# ABI of its own (libraw.so.20, .24 and, since 0.22.1, .25), so this is
# libraw25 and libraw25_devel, named as HaikuPorts names them, and programs
# that need another one get HaikuPorts' next to it.
#
# With JPEG (lossy DNG, and the embedded pictures of some cameras), zlib
# (deflated DNG) and OpenMP; without Little CMS, which only programs that give
# LibRaw color profiles need. libraw is the build for one thread at a time,
# libraw_r the one that is safe to use from several, which the translator
# links. CMake instead of LibRaw's autotools: libtool links C++ libraries
# against the cross compiler's libstdc++.a, which the toolchain does not have
# (tiff.sh). The sources and flags are those of its Makefile.am.
VERSION=0.22.3
NO_PACKAGE=1
SOURCE_URL=https://www.libraw.org/data/LibRaw-$VERSION.tar.gz
SOURCE_SHA256=789f3c33466210a1a0907f747a97c715d21bbf4af712f257fcbbd90111b227e4
SUMMARY="Library for reading and processing of RAW digicam images"
COPYRIGHTS="2008-2026 LibRaw LLC"
LICENSES="GNU LGPL v2.1
CDDL v1"
HOMEPAGE=https://www.libraw.org/
PACKAGE_REQUIRES="lib:libgomp >= 1
lib:libjpeg >= 62
lib:libz >= 1"
fetch_source() {
	fetch_tarball "$SOURCE_URL" "$SOURCE_SHA256"
}
build() {
	local abi
	abi=$(sed -n 's/^#define LIBRAW_SHLIB_CURRENT *//p' libraw/libraw_version.h)
	[[ $abi == 25 ]] || die "LibRaw's ABI is $abi: the package is named for 25"
	cat > CMakeLists.txt <<'CMAKE'
cmake_minimum_required(VERSION 3.16)
project(libraw CXX)
file(READ Makefile.am makefile)
string(REGEX MATCH "lib_libraw_a_SOURCES =([^\n]*\\\\\n)*[^\n]*" sources "${makefile}")
string(REGEX MATCHALL "src/[A-Za-z0-9_/]+\\.cpp" sources "${sources}")
list(LENGTH sources count)
if(count LESS 60)
	message(FATAL_ERROR "only ${count} sources found in Makefile.am")
endif()
foreach(name raw raw_r)
	add_library(${name} SHARED ${sources})
	target_include_directories(${name} PRIVATE .)
	target_compile_definitions(${name} PRIVATE USE_JPEG USE_JPEG8 USE_ZLIB)
	target_compile_options(${name} PRIVATE -w -fopenmp -idirafter ${GCC_HEADERS})
	# libgomp by name: -fopenmp at the link wants GCC's libgomp.spec, which
	# the cross compiler does not have
	target_link_options(${name} PRIVATE -Wl,--no-undefined)
	target_link_libraries(${name} PRIVATE jpeg z gomp)
	set_target_properties(${name} PROPERTIES VERSION 25.0.0 SOVERSION 25)
	install(TARGETS ${name} LIBRARY DESTINATION lib)
endforeach()
target_compile_definitions(raw PRIVATE LIBRAW_NOTHREADS)
install(DIRECTORY libraw/ DESTINATION develop/headers/libraw FILES_MATCHING PATTERN "*.h")
CMAKE
	# omp.h is among the target's GCC headers, where the cross compiler does
	# not look
	cmake_build -DCMAKE_SKIP_RPATH=ON \
		-DGCC_HEADERS="$SYSROOT/boot/system/develop/headers/gcc/include" \
		-DCMAKE_SHARED_LINKER_FLAGS="-specs=$UNWIND_SPECS -L$DEPS/develop/lib -L$DEPS/lib -Wl,-rpath-link,$DEPS/lib -Wl,-rpath-link,$SYSROOT/boot/system/lib $HASH_STYLE"
	normalize_stage
	local name library
	mkdir -p "$STAGE$PREFIX/develop/lib/pkgconfig"
	for name in raw raw_r; do
		library=$STAGE$PREFIX/lib/lib$name.so.25.0.0
		check_shared_unwinder "$library"
		${CROSS}readelf -d "$library" > _build/needed.txt
		grep -q 'NEEDED.*\[libjpeg\.so' _build/needed.txt || die "lib$name without JPEG"
		grep -q 'NEEDED.*\[libgomp\.so' _build/needed.txt || die "lib$name without OpenMP"
		cat > "$STAGE$PREFIX/develop/lib/pkgconfig/lib$name.pc" <<PC
prefix=$PREFIX
libdir=\${prefix}/develop/lib
includedir=\${prefix}/develop/headers

Name: lib$name
Description: $SUMMARY
Version: $VERSION
Libs: -L\${libdir} -l$name
Cflags: -I\${includedir}/libraw -I\${includedir}
PC
	done
	library_packages libraw25
}
