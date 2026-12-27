# airos-ci

Build pipelines for **air/OS**, the airos-works fork of Haiku
([airos-works/haiku](https://github.com/airos-works/haiku)). They run on the
self-hosted build server **airos-build** (Cisco C240, Ubuntu 26.04,
192.168.1.200) through GitHub Actions runners, one per repository. Summit,
whose WebKit engine takes most of a build server's time and memory, is built
on a server of its own, **airos-summit**
([below](#the-summit-build-server)).

| Pipeline | Runs from | On | Makes |
|---|---|---|---|
| Images | `airos-works/haiku` `.github/workflows/airos-images.yml` | pushes to `master`, nightly, by hand | `airos-x86_64.iso` (X399 and other PCs; EFI and BIOS), `airos-arm64.iso` (ROCK 5 ITX and other UEFI arm64 boards), `airos-rpi4.img` (Raspberry Pi 4 and 5 SD card for Balena Etcher, one image for both; boots with no install), `airos-cubie.img` (Radxa Cubie A7S SD card), and, built and smoke-tested but not published, `airos-riscv64.img` ([below](#the-risc-v-image)) |
| Applications | each app repository's `.github/workflows/airos.yml` → [`app.yml`](.github/workflows/app.yml) | pushes to `main` | x86_64 and arm64 packages of Amp, airTime, Kiri, Clipper, MSGA, airShot, AirTop, Burrow, Natter, Turbo Chook, Snap, WordCraft, Proton VPN, Proton Mail Bridge, Aurora and Code - OSS; every app builds from its `main` branch (Code - OSS from `haiku`, MSGA from `airos`); a rolling `latest` release and the "Latest builds" section of each README |
| Core and Mail | each desktop image build → [build-pinned.sh](apps/build-pinned.sh) | source pins and image SDK | Clipper, airStore and Mail with verified Deskbar links |
| Summit | `airos-works/summit` `.github/workflows/airos.yml` → [`summit.yml`](.github/workflows/summit.yml) | pushes to `main`, nightly at 13:17 UTC (two hours before the images) | `summit_webkit` (the WebKit engine), `summit` (the browser) and `summit_webkitlegacy` (HaikuWebKit's BWebView API on the engine); with `haiku-releases`, the first two for stock Haiku R1/beta6 (x86_64) and a stock arm64 nightly ([below](#builds-for-stock-haiku)) |
| SDKs and dependencies | this repository, [`sdk-deps.yml`](.github/workflows/sdk-deps.yml) | changes to `sdk/`, `deps/`, `lib/` or the fork pins, by hand | cross SDKs, third-party libraries, firmware, the GL stacks |

The applications and Summit go into the **package pool**
(`/data2/airos/packages/{x86_64,arm64,any}`). Each image build takes the
newest successful builds from that pool, and stops if any application in
`IMAGE_APPS` (`images/build-image.sh`) is missing from it. The desktop builds
pin Clipper and airStore in [core.lock.json](apps/core.lock.json) and
Mail in [mail.lock.json](apps/mail.lock.json). The image build checks
that each pin belongs to its declared release branch and verifies the
binaries and menu links. Turbo Chook remains a pool-only build.

## Optional applications

[airStore](https://github.com/airos-works/airStore) manages the Craft suite,
MSGA, Aurora, Code – OSS, GitHub Desktop, pgAdmin 4, Signal, Proton VPN,
Proton Mail Bridge, Weather and airCase. airDroid, airSteam and Telegram are available
on x86_64. New desktop images include the store and shared runtimes.
The smoke test checks the finished image for accidentally bundled apps.

The airVM repository's airSteam workflow builds the x86_64 launcher with
the pinned Linux guest from a versioned airVM release. Its headless KVM
test checks the guest display and audio before packaging. A Linux x86_64
runner needs KVM access, QEMU, cpio, zstd, Python 3 and the runtime libraries
listed in [the build notes](https://github.com/airos-works/airVM/tree/main/steam).
The airDroid package supplies QEMU and the renderer on the target.
To build locally, run `apps/ci-build-app.sh x86_64 airsteam airVM /path/to/airVM`.

To rebuild a candidate, use the app pipeline or run
`apps/build-pinned.sh SET ARCH OUTPUT_DIR` with the office, media, developer
or bridge pins. Follow the [airStore review and publication process](https://github.com/airos-works/airStore/blob/main/CONTRIBUTING.md)
to release a package. Catalog updates reach users independently of image builds.

When publishing an update, [release-feed.py](images/release-feed.py) keeps
the last bundled versions available as optional entries. System Updater
skips absent apps and retains existing installations. airStore detects
installed versions directly. Run `AIROS_UPDATE_KEEP=1 python3 images/test_store.py`
to exercise the transition across releases and feed pruning.

## Builds for stock Haiku

`AIROS_TARGET` says what a build is for: `airos` (the default) or a Haiku
release, `r1beta6`, for a stock installation of that release without any
air/OS change. Summit is built for both. For a release:

- the SDK is `sdk/build-release-sdk.sh ARCH r1beta6`
  (`/data1/airos/sdk/ARCH-r1beta6`). Its sysroot is the release itself:
  every package of its ISO (checked against the published SHA-256), its
  `haiku_devel`, the private headers of its commit, and HaikuPorts devel
  packages. Only the compiler (the same GCC 13.3 as the release's
  `gcc_syslibs`) and the host tools are the air/OS SDK's;
- every tree is the target's own, named after the SDK: `summit/x86_64-r1beta6`,
  `webkit-x86_64-r1beta6`, `gl/x86_64-r1beta6`, `appbuild-x86_64-r1beta6`;
- packages go to `/data2/airos/packages-r1beta6/ARCH`, which no image
  reads, and are published as the rolling `latest-haiku` release and the
  README's "Latest Haiku builds" section (`apps/publish.sh`).

Haiku has no arm64 release. arm64's `r1beta6` SDK is the arm64 nightly
image of a pinned revision of Haiku's `master` (hrev60523), whose packages
are versioned `r1~beta6_hrevN` like the release's, and there is no
HaikuPorts repository for arm64: the sysroot has only the image's packages
(Haiku and its bootstrap packages) and their devel parts, so Summit's arm64
engine for stock Haiku carries every library it needs that the image lacks
(OpenSSL, curl, Fontconfig, Scintilla, a softpipe Mesa, ...).

## Checking compiler settings

The image manifest records `toolchain.jam_defaults`. Start with
`gcc_defaults` and apply the Jam options for C, C++, the kernel and each
loader. The kernel uses its own flags and the loaders apply their platform
options last. These are the shared settings. A single source file can still
set its own options. To inspect one target, run `jam -an -c <target>` in a
configured scratch build and check `compile_commands.json`. Third-party
packages and separately built applications have their own recipes.

Jam reuses objects across compiler flag changes. Before building the SDK,
image or debug kernel, [compiler-flags.sh](lib/compiler-flags.sh) asks Jam
for the expanded settings and compares them with `compiler-flags` in that
build directory. A missing record, a change to the flags or a new cross
toolchain invalidates `objects/haiku`. The first build after adoption is
therefore a full target rebuild. Host tools and downloads survive.
The generic images share the SDK's settings and directory. The Pi and Cubie
have separate output trees. Use a clean build for changes to individual
Jamfiles that only alter local flags. Run `lib/test-compiler-flags.sh` with
Haiku Jam and GCC on PATH to exercise the cache.

## What the images contain

- Haiku from `airos-works/haiku` `master`, built with the CI profiles in
  `tools/airos/ci/UserBuildConfig`: `nightly-airos-x86_64`, `airos-arm64`,
  `airos-rpi4` and `airos-cubie`. They contain the fork's drivers and settings, and none of the
  lab tooling (no telnet shell, no SSH keys or password hashes).
- **Summit**, the default web browser (a post-install script makes it the
  preferred app for http/https links, HTML and XHTML), with its engine
  `summit_webkit`. The engine has GL compositing, WebGL, WebRTC and media
  playback. The package declares the unprivileged `summitweb` account
  (Summit's `resources/Summit.WebUser`, made by package_daemon at install or
  first boot) that its web processes run as, and installs the fonts those
  processes use in `data/Summit/Fonts` (Summit #522, Summit's
  `docs/hardening.md`), which its executable then does not carry again.
  The builds for stock Haiku have neither, and keep the fonts in the
  executable.
- `summit_webkitlegacy` (Summit's `legacy/`): `libWebKitLegacy`, HaikuWebKit's
  BWebView API (WebPositive's) on Summit's engine, with Summit's developer
  tools as its web inspector. It provides, replaces and conflicts with
  HaikuPorts' `haikuwebkit` and `haikuwebkit_devel`, so programs built for
  HaikuWebKit run on the image's engine and pkgman does not fetch
  HaikuPorts' engine for them. The images have no WebPositive (the tree
  stopped building it on 17 October 2026, Summit is the browser).
- Amp, airTime, Kiri, airShot and Burrow.
- **airStore** in Applications and **Clipper** in Office.
- **Mail** (airos-works/mail), which replaces Haiku's Mail: built from
  the reviewed `main` commit in `apps/mail.lock.json` by `build-pinned.sh mail`
  during image assembly, installed as `apps/Mail` with Haiku's Mail icon and
  its **Applications → Mail** Deskbar entry (verified), and made the preferred
  application for email messages and mailto links by a post-install script.
  Proton Mail accounts sign in inside Mail: the package carries the Bridge
  engine as the helper `lib/mail/ProtonEngine`, built from the Bridge fork's
  `cmd/mail-engine` at the `proton-bridge` commit pinned in the same lock file
  (with the Bridge build's Go toolchain), together with its license and
  source revision.
  It reads mail with Summit's engine. x86_64 links HaikuPorts' ICU 74,
  HarfBuzz, libxml2, curl and SQLite; ARM64 links the base system's ICU 74,
  GNU libiconv (`deps/recipes/libiconv.sh`, `airos_libiconv`), the libraries
  the arm64 `summit_webkit` carries (HarfBuzz, libxml2, curl, OpenSSL, SQLite)
  and HarfBuzz's subsetter statically from the engine's HarfBuzz commit. The
  tree leaves Haiku's Mail out of x86_64 and arm64 images
  (`build/jam/images/definitions/regular`); arm64 images take Mail only from a
  tree that does.
- **rclone** (airos-works/rclone, branch `airos`: upstream's release with
  the Haiku port in its `airos` directory), on every target, riscv64
  included: the `rclone` command, and the engine of **Cloud Storage**, the
  Haiku tree's preferences panel and `cloud_storage_server`, which keep
  folders in sync with Dropbox, Google Drive, OneDrive, Proton Drive,
  Nextcloud and other services (the tree's `docs/airos/CLOUD-STORAGE.md`).
  `deps/build-rclone.sh` builds the package with the fork's own
  `airos/build.sh` and the air/OS Go toolchain, without cgo, from the commit
  pinned in `forks/forks.lock.json`; its Go modules are downloaded once into
  `$AIROS_CACHE/rclone` (pinned by the fork's `go.sum`). It cannot mount
  remotes (no FUSE without cgo) and does not update itself.
- **Snap** (airos-works/snap), in Deskbar's Demos folder beside GLTeapot: a
  photo booth whose camera effects are GLSL shaders on the GPU, some of them
  reacting to the microphone or to music. It runs only where OpenGL 3.1 is
  hardware accelerated (tested on AMD's radeonsi; NVIDIA's Zink and the ARM
  boards' drivers where they offer 3.1) and says why elsewhere. arm64
  builds link the GL stack's libglvnd (`deps/build-gl.sh`), which the arm64
  SDK does not have.
- Runtime dependencies for existing installations and store apps, including
  Node.js 22 for Aurora and Python 3.12 and the PostgreSQL client on arm64.
- **Docker** (the `docker`, `compose` and `docker_desktop` app jobs): the CLI
  (`docker_cli`), the Engine (`docker_engine`) with `containerd` and the
  buildx plugin (`docker_buildx`), Compose (`docker_compose`) and Docker
  Desktop (`dockerdesktop`), on both architectures.
  Docker Desktop appears in Deskbar’s Developer folder.
- **AirTop** (airos-works/airtop), a system monitor in Applications.
- **airCal** (airos-works/airCal), calendars and to-dos with Google
  Calendar, CalDAV, Google Tasks and Todoist sync, on every target, in the
  Deskbar's **Applications** folder (its package's own link).
- **Photos** (airos-works/photos), the photo library: timeline, people
  (Neural Kit), edits, RAW through LightCraft's engine, camera, phone and
  card import and Immich sync, on every target, in the Deskbar's
  **Applications** folder (its package's own link). Its `photos_agent`
  (a `user_launch` job) opens it when a camera, phone or card is connected.
- **airImager** (airos-works/airimager), which writes air/OS images (the
  `.iso.xz`/`.img.xz` downloads, `.iso`, `.img`) to USB sticks and SD cards
  and verifies them, on every target, in the Deskbar's **Utilities** folder.
- Raspberry Pi 4 and Cubie A7S: **AirPins** (airos-works/AirPins), the GPIO
  tool for their pin headers.
- x86_64: Qt 6 (`qt6_base` and what it needs): HaikuPorts' package with the
  Haiku platform plugin from airos-works/qt6-haikuplugins `airos`, which draws at
  the desktop's density and reconnects existing tray icons after missed
  heartbeats, at HaikuPorts' revision plus 101
  (`deps/build-qt-airos.sh`). Qt programs installed from HaikuDepot, such as
  Telegram, use it and are sharp at 125 to 175 percent.
- curl with HTTP/3 on both architectures (`deps/recipes/curl.sh`: curl
  8.24.0 with ngtcp2 1.25.0 and nghttp3 1.18.0 on OpenSSL 3.5's QUIC
  interface, as `airos_ngtcp2` and `airos_nghttp3`). On x86_64 it is packaged
  as `curl`, with HaikuPorts' curl's provides and what it links besides
  (libpsl, libssh2), and takes its place in the image (the tree's CI
  `UserBuildConfig`); on arm64 it is `airos_curl`.
- LibRaw 0.22.3 on both architectures (`deps/recipes/libraw.sh`), as
  `libraw25`, for Haiku's RAW translator, which is built against it through
  `HAIKU_LIBRAW_PACKAGES_DIR`: the build system's HaikuPorts list pins 0.20.2
  of 2020, which does not know newer cameras, and arm64's repository has none.
  Programs that need another ABI (`libraw24`) get HaikuPorts' beside it.
- arm64: libraries built from the airos-works forks or releases (`airos_*`
  packages: OpenSSL 3.5, curl, nghttp2, SQLite, TagLib, PCRE2, Scintilla,
  Lexilla),
  `rock5_ffmpeg` (FFmpeg 6.1.6 with Rockchip MPP hardware decoding),
  `wpa_supplicant`, libpng 1.6.44 as `libpng16` (Haiku's PNG translator is
  built with it), FreeType 2.14.3 as `freetype` (app_server's font engine,
  built as HaikuPorts builds it for x86_64, with PNG; only bzip2 is left out;
  in place of the arm64 repository's bootstrap 2.6.3; Haiku is compiled
  against it), the picture libraries of the JPEG, WebP, TIFF, JPEG 2000,
  AVIF and ICNS translators x86_64 has, under HaikuPorts' names
  (`libjpeg_turbo`, `libwebp`, `tiff`, `jasper`, `openjpeg`, `dav1d`,
  `libavif1.0`, `libicns`, with `libaom` as libavif's encoder; Haiku builds
  the translators against them through `HAIKU_ARM64_IMAGE_LIBRARIES_DIR`),
  and the GL stack:
  - ROCK 5: Mesa Panfrost with the Mali CSF firmware;
  - Pi 4 and 5: Mesa V3D and V3DV (V3D 4.2 and 7.1);
  - Cubie A7S: Mesa PowerVR Vulkan, Zink OpenGL and its firmware, built by
    `deps/build-cubie.sh` from the Haiku tree’s pinned Mesa source and patches.
    The same recipe builds U-Boot and stages the pinned Radxa boot chain and
    AIC8800 firmware with the distributor’s notices. `sdk/build-cubie-host.sh`
    unpacks the Linux cross compiler and OpenSSL host headers from the
    checksum-pinned `sdk/cubie-host.lock.json`, without replacing the host’s
    Haiku multilib tools or requiring root.
  - Apple M1 (iMac): Mesa asahi (`mesa-asahi`, branch `airos-25.3.6-asahi`,
    with its host `asahi_clc`) as an EGL vendor of its own
    (`image-inputs/arm64/apple-agx`, `AIROS_CI_APPLE_AGX`), for the Haiku
    tree's Apple image (`@apple-airos`, `tools/apple-silicon`), which is built
    outside CI from these inputs; no CI image carries it.
- arm64: ICU 74 (`icu74`) and ncurses 6.6 (`ncurses6`) built by CI
  (`deps/recipes/icu74.sh`, `ncurses6.sh`) in place of the arm64 repository's
  bootstrap builds, whose `libicuuc`, `libicui18n`, `libicuio` and
  `libncurses++w` carried private copies of libgcc's unwinder: a C++
  exception that passed through them ended the program. CI's link
  `libgcc_s`, like everything else CI builds (`shared-unwinder.specs`), and
  find their data in `/boot/system/data`. The tree's CI `UserBuildConfig`
  keeps any repository package that CI has its own build of out of arm64
  images.
- arm64: GNU Bison 3.8.2 (`bison`) built by CI (`deps/recipes/bison.sh`) in
  the images, as x86_64 images have HaikuPorts' bison, with the repository's
  m4. The arm64 repository's `bison_bootstrap` held the build machine's
  bison, an x86-64 Linux program (haiku#342); `images/package-repo.py` now
  leaves out any package with a program or library that is not for the
  repository's architecture.
- arm64: zstd packages can be read. Every arm64 Haiku build (the SDK's and
  the images') has the zstd build feature, from Zstandard 1.5.7 packages CI
  builds (`deps/recipes/zstd.sh`, into `image-inputs/arm64/zstd`): packagefs,
  the boot loader and the package kit read zstd, and the images carry the
  `zstd` package. Since 28 October 2026 the packages CI and the build make
  are zstd-compressed too (`HAIKU_PACKAGE_DEFAULT_COMPRESSION=zstd`), as on
  x86_64: arm64 images read zstd since 27 October, older arm64 installs are
  reflashed. jam takes both settings from the environment (`lib/env.sh`
  `zstd_build_feature`), and a change of them builds the arm64 Haiku objects
  and the host package tool again, since jam does not recompile objects whose
  flags changed.
- Every image includes the CA root certificate package for HTTPS.
- Every image has the system fonts: HaikuPorts' `noto` (Noto Sans, the
  default UI font, and Noto Sans Mono, the default fixed font) and
  `noto_sans_cjk_jp`. Haiku's arm64 repository has only a 2017 bootstrap
  `noto` without Noto Sans Mono, so ARM64 images stage the current packages
  instead and the bootstrap one stays out.
- x86_64: HaikuPorts' packages for what the applications need. The x86_64
  `summit_webkit` carries a private Mesa with EGL (llvmpipe, zink), which
  needs HaikuPorts' LLVM 21 and Vulkan loader. Whatever the packages CI puts
  in the image still require (summit_webkit's libxslt, woff2 and libexecinfo,
  mupdf's GLib, Aurora's Node.js) is resolved from HaikuPorts: jam installs
  what its HaikuPorts list has, the rest goes in as package files.
- x86_64: the X399 workstation's NVIDIA stack, in
  `system/non-packaged`, so the boot menu's "Disable user add-ons" turns it
  off:
  - `nvidia_rm` (X547's Haiku OS layer with the RM core of NVIDIA 570.86.16)
    and its accelerant;
  - NVK (Vulkan, airos-works/mesa-nvk, cross-built with Rust for its shader
    compiler);
  - the Zink OpenGL renderer (Mesa 22.0.5), which the boot script switches
    on only where there is an NVIDIA card;
  - the NVDEC H.264 decoder, which offers nothing on machines without an
    NVIDIA card.

  See [docs/x86_64-gpu.md](docs/x86_64-gpu.md).
- x86_64: the AMD GPU driver **amdgpu_drm** (Linux 6.18's amdgpu on a Linux
  compatibility layer, `airos-works/linux-drm`) and **amdgpu_firmwares** (every
  amdgpu file of linux-firmware 20260916), as packages in `system/packages`;
  app_server drives it through the `amdgpu_kms` accelerant in `haiku.hpkg`.
  Its user land (libdrm, libva, libglvnd, Mesa's radeonsi, RADV and VA-API
  driver, the `amduvd` decoder) is in `system/non-packaged/amdgpu`, linked
  into place at boot only where amdgpu_drm drives a GPU.
  See [docs/x86_64-gpu.md](docs/x86_64-gpu.md#amd-amdgpu_drm).
- Wi-Fi and Bluetooth firmware (Intel, Realtek, MediaTek, Broadcom for the
  Pi) from `airos-works/airos-firmware` and the Raspberry Pi firmware forks.

Each image comes with a `manifest.json` listing every package that went in,
with its SHA-256, the Haiku commit and the airos-ci commit that built it
(`recipe`: its fork pins, with core and mail sources recorded separately), also named in the GitHub release. Images are smoke-tested in QEMU:
x86_64 and arm64 must reach the graphical session; for the Pi, the SD card
layout is checked. Cubie validates the GPT, boot-chain sectors and ESP files,
then boots the image through UEFI on QEMU’s ARM64 virt machine. These checks
do not emulate the boards’ GPUs or qualify their physical hardware.

On x86_64 the ISO stays outside the HTTP tree until all boots pass.
Every boot must open the welcome prompt,
follow the Install action through the README and get an answer from the
Installer window. The guest stops before selecting a target disk. With user
add-ons enabled, the NVIDIA probe must run and leave the resource manager
unloaded on QEMU's standard VGA (haiku#344).

x86_64 boots four times, with a legacy BIOS from a CD and from an EHCI USB
stick on an Ivy Bridge CPU model (`serial-bios-usb.log`), and with UEFI
(OVMF) from a USB stick and from an NVMe drive through the EFI system
partition, as a PC does; the UEFI boots' logs and screenshots are
`serial-uefi-usb.log`, `screen-uefi-usb.png`, `serial-uefi-nvme.log` and
`screen-uefi-nvme.png`. The arm64 and Cubie boots have an empty NVMe drive
beside the stick; on every boot with a drive, `nvme_disk` must attach to it
during the boot device scan. The nightly (and manually started) x86_64
builds also build the `haiku` package with the kernel's debug checks at
level 2 (`DEBUG_KERNEL=1`, its own build directory `haiku-x86_64-kdebug2`,
published in the image's `debug-kernel/` folder; a build that fails is named
in the smoke log but does not stop the image), and the smoke test boots the image once more from
NVMe with it in place of the image's own (`uefi-nvme-kdebug2`): lock and
interrupt-state assertions, and new kernel memory filled with `0xcc`, where
QEMU's memory starts out zero. Both only cover what QEMU makes happen: the
`nvme_disk` boot panic fixed in haiku 2bc5e42fb7 (an admin-queue interrupt
during start-up, which QEMU's NVMe controller never sends) passes them.
Every boot also runs regression checks: the test
programs the Haiku tree lists in `tools/airos/ci/guest-tests` (built with the
image, published in its `guest-tests/` folder) are copied into the smoke
test's copy of the image and run once at boot by `images/guest-tests.py`, with
their output on the serial log, and each must exit with 0; and the UEFI boots
give QEMU's xHCI 30 ports with the keyboard and tablet on ports 25 and 27,
which must enumerate (a root hub clamped to 16 ports once hid devices on the
upper ports), plus a full-speed QEMU hub on port 26 with a mouse behind it,
which the guest test `usb_hub_child_test` must find (xHCI once gave devices
behind such a hub a wrong route string). Images are served at
`http://airos-build.local/images/<target>/latest/`.
After the smoke test, `images/publish-github.py` verifies the compressed and
uncompressed image hashes, uploads the image, SHA-256 file and manifest to a
draft GitHub release, verifies GitHub's asset digests, then publishes it as
an immutable prerelease in `airos-works/haiku`. Tags start with
`image-x86_64-`, `image-arm64-`, `image-rpi4-` or `image-cubie-`. Re-running the publisher
verifies an existing published release without replacing its assets.
The public website discovers the newest published release for each target.

Each image is also a **release for System Updater** (airos-works/haiku
`docs/airos/SYSTEM-UPDATER.md`) when its tree supports it:
`images/release-inputs.py` names the release (its id is the image
directory's name) and lists CI's files for jam, which puts them into the
`airos_payload` package and the release's identity into `airos_release`;
`images/release-feed.py extract` copies the image's packages out after the
build, and after the smoke test the images workflow runs `release-feed.py
publish TARGET IMAGE_DIR`, which adds the release to
`/data2/airos/artifacts/updates/TARGET/` (packages by SHA-256,
`builds/<id>/update.json` with what changed since the release before it,
`index.json`), served at `http://192.168.1.200/updates/TARGET/`. The newest
twelve releases are kept. A package built again with nothing but new file
times (the pinned apps after each Haiku commit) lists the release before's
SHA-256 as `equivalent`, so that installed systems keep their copy.

Machines update from **GitHub**, not from the build server: then
`images/publish-feed-github.py TARGET` mirrors the newest six releases of
that feed to airos-works/haiku's Releases. Each release is a prerelease
`update-TARGET-<id>` with its `update.json` and only the packages no earlier
one has (an `equivalent` rebuild points at the copy already there); the
rolling prerelease `updates-TARGET` holds `index.json`, replaced last. That
is the feed address new images name
(`https://github.com/airos-works/haiku/releases/download/updates-TARGET/`;
`AIROS_UPDATE_FEED` overrides it). Running it again only adds what is
missing; releases the index dropped are deleted once no kept one uses their
files. arm64 images get HTTPS for this through Haiku's SSL build feature with
CI's `airos_openssl` (`HAIKU_ARM64_OPENSSL_PACKAGE`).

First-boot setup can grow the Pi's system volume to fill the SD card:
[docs/rpi4-sd-auto-resize.md](docs/rpi4-sd-auto-resize.md).

## The RISC-V image

`images/build-image.sh riscv64` builds `airos-riscv64.img`, an SD card image
for RISC-V boards whose firmware offers UEFI, with the boot chain of the
ClockworkPi uConsole and DevTerm R-01 (Allwinner D1) ahead of its first
partition. The Haiku tree's `docs/riscv64/README.md` says what it runs on;
on 2026-11-30 that is QEMU only.

- **Not published.** The workflow builds and smoke-tests it and skips every
  publishing step for it: no GitHub prerelease, no System Updater feed (the
  image is no release: it has no `airos_release` package), nothing on the
  website. The image stays on the build server
  (`$AIROS_ARTIFACTS/images/riscv64/<stamp>/`, as every target's), which is
  where to take it from for a test. Publishing it means removing the
  `matrix.target != 'riscv64'` conditions in the Haiku tree's
  `.github/workflows/airos-images.yml`, giving `images/publish-github.py` the
  target, and deciding on a System Updater feed.
- **Contents**: the system as the tree builds it (`@airos-riscv64` in
  `tools/airos/ci/UserBuildConfig`) with HaikuPorts' riscv64 packages, and
  `rclone` (`deps/build-rclone.sh`: Go cross-compiles it, so it is the one
  package CI builds for riscv64), which the tree's Cloud Storage preferences
  sync with. None
  of the applications, Summit or the libraries CI builds exist for riscv64,
  and the image takes nothing else from the package pool.
- **SDK**: `sdk/build-sdk.sh riscv64` builds the cross compiler and the tree
  in `$AIROS_BUILD/haiku-riscv64`, as for the other architectures.
- **Boot chain**: the tree's `tools/riscv64/d1/build-u-boot.sh` (a pinned
  commit of smaeul/u-boot `d1-wip`, with OpenSBI) and
  `tools/riscv64/build-sd-image.sh`. Its host tools come from
  `sdk/build-riscv64-host.sh`: the riscv64 Linux cross compiler, OpenSBI,
  SWIG and OpenSSL's headers, unpacked from the checksum-pinned Ubuntu
  packages of `sdk/riscv64-host.lock.json` without root, like the Cubie's.
  The build server needs the Python headers (`python3-dev`) besides.
- **Smoke test**: the partition layout and the SPL at 8 KiB are checked, then
  QEMU's `virt` machine boots the image twice with one CPU and 1 GiB (as the
  R-01), U-Boot in S-mode as the UEFI firmware (the lock file's `u-boot-qemu`):
  on the generic CPU and on QEMU's T-Head C906. QEMU has no Allwinner D1
  machine, so the R-01's own boot chain, its memory attribute bits, interrupt
  controller and SD card controller are not exercised.

## Build dashboard

`http://192.168.1.200/` (also `http://airos-build.local/`) shows:
- the latest image of each target, with its smoke-test screenshot;
- buttons that start a new build from the latest master of x86_64,
  ARM64/EFI, Raspberry Pi, Cubie A7S, or all four. Optionally the build is clean,
  with Haiku compiled from scratch;
- for every build in progress, whoever started it (the page, CI or a
  shell): its stage, a progress bar, the time elapsed, an estimate of the
  time left from the stages of earlier builds of that image, jam's targets,
  and the log.

`dashboard/server.py` runs as the systemd service `airos-dashboard`, behind
the nginx that serves the files under `/images/`. `images/build-image.sh`
and `images/smoke-test.sh` record each build in `/data2/airos/builds`
(`lib/status.py`). Set it up, or update it, with
`sudo dashboard/install.sh`.

### airBench reports

On images with guest tests, airBench and coreutils timeout, the guest runs
`airbench --quick --json` after input_server responds. It has a 30-second
limit. A missing or incomplete measurement leaves the regression tests in
place. Performance numbers never decide whether to publish.

A successful smoke test with measurements writes `airbench.html` and
`airbench.json` alongside the image. The dashboard and build summary link
to the report. Each boot path uses the latest matching successful run on
the same host, target, guest CPU, memory size, kernel name, thread count,
filesystem and workload profile. Debug boots have separate histories.
The report keeps raw samples, Jam defaults and build sizes for that image.
Binary sizes come from release build outputs before packaging.

For a comparison of two standard airBench exports from one physical
machine, run the following in this checkout and open the resulting HTML.

```sh
python3 images/airbench.py compare baseline.json candidate.json -o report.html
```

See the [workloads and measurement guide](https://github.com/airos-works/haiku/blob/master/src/apps/airbench/README.md).

## Repository layout

| Path | What |
|---|---|
| `lib/` | `env.sh` (server layout, locks), `sdk.sh` (cross SDK environment), `fork.sh` (check out a fork at its pinned commit) |
| `sdk/build-sdk.sh ARCH [REF]` | builds Haiku at REF: `haiku.hpkg`, `haiku_devel.hpkg`, the host tools, a sysroot. Writes `/data1/airos/sdk/ARCH` |
| `sdk/build-release-sdk.sh ARCH RELEASE` | the SDK of a stock Haiku release (`x86_64 r1beta6`; `arm64 r1beta6`: a pinned arm64 nightly) from the release's own packages. Writes `/data1/airos/sdk/ARCH-RELEASE` |
| `deps/build-deps.sh ARCH` | arm64: the app libraries from the forks (`deps/recipes/`) as `airos_*` packages, and libpng, FreeType and the translators' picture libraries as HaikuPorts' `libpng16`, `freetype`, `libjpeg_turbo`, ... and their `_devel` packages (also run by each arm64 image build). x86_64: HaikuPorts packages (`deps/haikuports.py`) |
| `deps/build-firmware.sh` | firmware packages and image inputs, checked against pinned hashes |
| `deps/build-gl.sh` | arm64 GL: Mesa Panfrost (ROCK 5), V3D and V3DV (Pi), asahi (Apple M1, staged for the Haiku tree's Apple image only), libglvnd, GLU, GLTeapot, GLInfo and Terminal's OpenGL renderer (`system/non-packaged/add-ons/Terminal`; Haiku builds it only with its mesa build feature, which arm64 lacks); run by every ROCK 5 and Pi image build |
| `deps/build-gl-private.sh [ARCH]` | the private GL stack of Summit's engine where the system has no EGL: libglvnd and Mesa, x86_64 with llvmpipe, softpipe and zink; with `AIROS_TARGET=r1beta6`, against that release (arm64: softpipe only) |
| `deps/build-nvidia.sh` | x86_64 NVIDIA: `nvidia_rm`, `nvidia_rm_modeset`, the accelerant, the NVDEC media add-on |
| `deps/build-amdgpu.sh` | x86_64 AMD: the `amdgpu_drm` and `amdgpu_firmwares` packages, the `amduvd` media add-on, the image's AMD user land |
| `deps/build-amdgpu-userland.sh` | x86_64 AMD GPU user land: libdrm, libva, libglvnd, Mesa (radeonsi, RADV, VA-API), static FFmpeg for `amduvd` |
| `deps/build-nvk.sh`, `deps/build-zink.sh` | x86_64: NVK (Vulkan) and the Zink renderer add-on of the OpenGL kit; run by every x86_64 image build |
| `sdk/build-rust.sh` | a pinned Rust nightly with std for x86_64 and ARM64 Haiku; bindgen and cbindgen for NVK's NAK |
| `apps/build-app-packages.sh` | cross-builds the applications, `summit_webkit`, `summit` and `summit_webkitlegacy` into Haiku packages |
| `apps/ci-build-app.sh`, `apps/publish.sh` | the CI step of the app pipelines; the release and README update |
| `summit/` | the Summit pipeline: engine libraries (`build-deps.sh`), WebKit (`build-engine.sh`), packages (`build-summit.sh`); between the two build servers: `sync-sdk.sh` (the SDKs to the Summit server), `take-packages.sh` (its packages to the main one), `engine-for-apps.sh`; `update-website.sh` (the website's download links after a release) |
| `images/` | `build-image.sh TARGET` (`CLEAN=1`: Haiku from scratch), `smoke-test.sh TARGET`, the nginx that serves the images and the dashboard |
| `dashboard/` | the build dashboard (`server.py`, `index.html`, `install.sh`) |
| `forks/` | the third-party sources as airos-works forks: `forks.json` (what and how), `forks.lock.json` (pinned commits), `make-forks.py`, `patches/` |
| `runner/register-runner.sh REPO` | adds a self-hosted runner for a repository (`--org`: one for the whole organization) |
| `server/provision.sh` | the build server's package setup after an Ubuntu install |
| `server/setup-summit-server.sh`, `server/summit-autoinstall/`, `server/summit-sdk-serve.sh` | the Summit build server: its set-up after the install, the unattended Ubuntu install through CIMC, and the main server's side of the SDK mirror |

## Third-party sources: the forks

Every third-party component the images or packages build from is a
repository under [github.com/airos-works](https://github.com/airos-works), on an
`airos-*` branch: upstream at a release tag, plus the air/OS patches as
commits. These include Mesa, libglvnd, FFmpeg, Rockchip MPP, OpenSSL, curl,
SQLite, ICU, WebKit, the firmware, wpa_supplicant, OpenVPN and the rest.
`forks/forks.json` says how each is made: a GitHub fork plus patches, an
import of a release tarball, or a branch at an upstream tag. It also says
where each patch comes from: the Haiku or Summit tree at a pinned commit, or
`forks/patches/`. The builds check out exactly the commits in
`forks/forks.lock.json`.

```sh
forks/make-forks.py --only mesa --force   # remake one fork after changing its patches
```

## Build server layout

| Path | What |
|---|---|
| `/data1/airos/sdk/ARCH` | cross SDKs (`env.sh`, sysroot); `ARCH-RELEASE` for a stock Haiku release |
| `/data1/airos/build`, `/data1/airos/src` | Haiku build directories and worktrees; WebKit trees |
| `/data1/airos/deps/ARCH` | the third-party prefix the app builds compile against |
| `/data1/airos/summit/ARCH` | Summit's engine libraries and its SDK snapshot (`ARCH-RELEASE`: the Haiku build's) |
| `/data1/airos/gl`, `/data1/airos/image-inputs` | GL stacks, firmware and other files the images take |
| `/data2/airos/packages` | the package pool |
| `/data2/airos/packages-RELEASE` | packages for a stock Haiku release (not in any image) |
| `/data2/airos/artifacts/images` | images (the last five per target), served over HTTP |
| `/data4/airos/symbols` | symbol tables of Summit's stripped binaries, every build, served over HTTP at `/symbols/` ([below](#symbols-of-summits-packages)); in `/data2/airos/artifacts/symbols` until `/data4` exists |
| `/data2/airos/cache`, `/data2/airos/work`, `/data2/airos/locks` | downloads and git caches, scratch space, `flock` locks |
| `/data1/runner/REPO` | the GitHub runners (user `ghrunner`) |

Summit's own trees (`/data1/airos/summit`, `/data1/airos/{src,build}/webkit-*`)
are on the [Summit build server](#the-summit-build-server).

`/data2/airos/artifacts` and `/data2/airos/cache` are bind mounts of
`/data3/airos/artifacts` and `/data3/airos/cache`. /data3 is a RAID10 of six
1.2 TB SAS disks (`server/setup-data3.sh`). /data1 and /data2 are SSDs and
keep the build trees and job scratch. /data4 is a RAID10 of four more 1.2 TB SAS disks
(`server/setup-data4.sh`, added 11 November 2026) for symbols and debug
information only.

Jobs from different repositories run at the same time. They coordinate
through locks:
- `haiku-ARCH`: exclusive to rebuild an SDK, its dependencies or an image;
  shared by app builds (`haiku-ARCH-RELEASE` for a release SDK, whose users
  also hold `haiku-ARCH` shared for its compiler).
- `summit-ARCH`: the Summit pipeline (`summit-ARCH-RELEASE` for a release).
- `webkit-build`: one engine compile at a time.
- `packages-ARCH`: updates to the pool.

## The Summit build server

**airos-summit** (Cisco UCS C240 M4SX, two Xeon E5-2680 v4: 56 threads,
104 GB; Ubuntu 26.04; `airos-summit.local`, DHCP on its 10 GbE port) builds
Summit and nothing else, since 21 November 2026: an engine build used most
of airos-build's memory beside the image and application builds (the kernel
killed runners there several times). Summit's workflow
([`summit.yml`](.github/workflows/summit.yml)) has four jobs:

1. `airos`, on the runner labelled `airos-summit`: the whole Summit pipeline
   for air/OS, with the engine's source and build trees, Summit's libraries
   and the packaging on that server; then the check below and the release
   `latest`, with both architectures or not at all.
2. `pool`, on airos-build: `summit/take-packages.sh` takes the packages into
   the package pool, the engine into `DEPS` for the applications that link it,
   and the symbols.
3. `haiku`, on `airos-summit` again, after `airos`: the same for stock Haiku,
   checked on R1/beta6 and released as `latest-haiku`. For some hours air/OS
   has the newer Summit; a failure here changes nothing for air/OS.
4. `haiku-pool`, on airos-build: the stock Haiku packages.

The whole run holds one lock, so a pool job never finds the packages of a
newer run on the build server. Packages stay with the run as artifacts for 14
days, also those of an architecture that was built before the run failed.

**The check** (`extension-handshake`) runs the x86_64 packages in a throwaway
copy of a virtual machine (Summit's `tools/haiku-vm/test-extension-handshake.py`).
The air/OS one, `/data1/airos/summit-vm-airos`, is made from the newest
published image (`tools/haiku-vm/airos-vm.sh`). Summit's
`tools/release/airos-minimum` names the oldest supported air/OS. Each package
must pass Summit's ABI audit against that baseline before it can be built.
If the newest image predates the packages' requirement, `summit/check-image.sh`
arranges for the disposable copy to get the SDK's own `haiku.hpkg` for the
check. The release text and website name the revision the packages require.
There the published release is installed first and used, then updated: the
profile must keep a site's data and its extension, and Summit must quit and
start again. The stock Haiku one is `/data1/airos/summit-pgo/vm`.

After it publishes, each of the two build jobs also updates the download page of
[summitbrowser.works](https://summitbrowser.works) (`airos-works/summit-website`,
the workflow's `website` input): the rolling releases are recreated on every
build and the file names carry the build's date, so the site's links to the
build before are dead from that moment. `summit/update-website.sh` clones the
site, has its `scripts/sync.py` read the new releases (failing unless the one
just published is this build's commit), builds and checks the site, and pushes
`data/releases.json`; that push deploys the site. It pushes with a deploy key
of the website repository, the secret `SUMMIT_WEBSITE_DEPLOY_KEY` of
`airos-works/summit` passed as `website-deploy-key`: the job's own token
reaches only the repository it runs in, and a push made with it would not
start the site's workflow. A failed update fails the run and leaves the other
jobs alone; `gh workflow run pages.yml -R airos-works/summit-website` repairs
the links by hand.

The server has the same paths as airos-build (the SDKs' `env.sh` files and the
Haiku host tools name them): `/data1/airos`, `/data2/airos` and
`/data4/airos`, bind mounts of one RAID10 of eight 1.2 TB SAS disks (`/data`,
4.4 TB); `/` is a RAID1 of three 600 GB disks. It builds no SDK:

- **SDKs, from airos-build.** Before every snapshot of an SDK
  (`summit/lib.sh`), `summit/sync-sdk.sh` mirrors what the pipeline reads of
  it: the SDK, the GL stack, the cross compiler, the host tools, the image's
  packages, the MIME database with its attributes, and `DEPS`. The runner's
  environment names the source (`AIROS_SDK_FROM=USER@airos-build.local`); the
  runner user's SSH key is in that account's `authorized_keys` with
  `server/summit-sdk-serve.sh` as its command, which allows nothing but an
  rsync read of `/data1/airos` under the SDK's lock, which is held, shared,
  for the whole copy. A run costs seconds when nothing changed. An SDK or
  image build on airos-build holds that lock for its whole run; when it is
  not free within `AIROS_SDK_WAIT` seconds (default 300), Summit is built
  against the mirror as it is, the SDK from before that build, and does not
  wait behind the images (on airos-build it did, up to an hour).
- **Packages and symbols, to airos-build.** The server runs an rsync daemon
  that lets airos-build read its trees (modules `data1`, `data2`, `data4`),
  and the `pool` job fetches from it. The symbol store on airos-build
  (`/data4/airos/symbols`, served at `/symbols/`) is a mirror of the Summit
  server's, the only one that files symbols.

Setting it up again:

1. Ubuntu: `server/summit-autoinstall/make-iso.sh` makes an unattended
   install ISO (`/` on the RAID1, the account, SSH keys); its header has the
   CIMC commands that boot it as virtual media. GRUB comes from the virtual
   DVD and fetches the kernel and the ISO over the network: the BMC's virtual
   media reads at 1 MB/s and failed under the installer.
2. On the server: `sudo server/setup-summit-server.sh` (the RAID10, the
   `airos` group and `ghrunner`, the packages of `server/provision.sh`, swap,
   the memory guard, the rsync daemon, the SSH key). The memory guard gives
   the CI runner and Docker's containers one budget, `builds.slice` (what the
   other two leave: 104 GB of 216), logins `user.slice` (`USER_MEM_GB`,
   100 GB) and the system 12 GB. The budgets may not swap: builds that want
   more lose a compile to the OOM killer instead of swapping the server to a
   standstill.
3. On airos-build: `install -m 755 server/summit-sdk-serve.sh
   ~/.local/bin/summit-sdk-serve`, and the key line the set-up printed into
   `~/.ssh/authorized_keys`.
4. The runner: `RUNNER_LABEL=airos-summit
   RUNNER_ENV='AIROS_SDK_FROM=USER@airos-build.local ENGINE_JOBS=32'
   runner/register-runner.sh summit airos-summit.local`, then
   `sudo server/setup-summit-server.sh` again, which puts the runner into
   `builds.slice`.
5. Optionally copy Summit's trees from another server with their owners and
   times (`/data1/airos/{src,build}/webkit-*`, `/data1/airos/summit`,
   `/data2/airos/work/summit-deps-*`, `/data2/airos/cache/forks`, the symbol
   store): the libraries are then not built again. After a copy, or a
   `chown`, run `git update-index --refresh` in each `src/webkit-*` tree:
   the files' inodes and change times differ from what git's index
   recorded, and the pipeline's `git checkout -f` otherwise writes all
   79 000 files again, which rebuilds the whole engine. A full engine build
   takes about 25 minutes there (11 700 steps at 32 jobs, peaking near
   65 GB).

## Symbols of Summit's packages

Summit's packages ship stripped (the engine's libraries `--strip-unneeded`),
and its crash reports name frames by image and offset. Before stripping,
`build-app-packages.sh` saves each binary's symbols and line tables (`objcopy
--only-keep-debug`) for `summit_webkit`, `summit` and `summit_webkitlegacy`,
and [`apps/store-symbols.py`](apps/store-symbols.py) files them in
`$AIROS_SYMBOLS` (`/data4/airos/symbols`, a disk array of its own), served
at `http://airos-build/symbols/`:

- `build-id/ab/cdef….debug.xz`: the symbol table, by GNU build ID. The
  engine, Summit and libWebKitLegacy are linked with `--build-id`, and the
  crash reports print each image's ID. Kept.
- `build-id/ab/cdef….lines.xz`: the line tables, for binaries built with
  `-g1` (files, lines and inlined calls, no variables; the code is the same):
  the engine (`summit/build-engine.sh` sets the init cache's
  `SUMMIT_DEBUG_LINES`, since 12 November 2026), Summit and libWebKitLegacy. Removed 180 days after the last build that
  has them (`SYMBOLS_LINES_DAYS`).
- `sha256/….debug.xz`: binaries without a build ID (the engine's third-party
  libraries), by the SHA-256 of the shipped file.
- `builds/PACKAGE-VERSION-ARCH.json`: each build of that version (target SDK,
  commit, time, every binary with its ID, SHA-256 and objects).

An object is written once, so an unchanged rebuild (the nightly pool refresh)
adds nothing but its entry. Per target and build: about 8 MB of symbol tables
and 180 MB of line tables, so about 1.5 TB of line tables a year at the
current build rate, which pruning holds at about 0.8 TB. They are staged in
`$AIROS_SYMBOLS/.incoming` (about 1.5 GB per engine), not on /data2. A
failure to store them is a warning and leaves the package alone.
`AIROS_SYMBOLS=` (empty) keeps none, for test builds. Summit's
`tools/symbolize-crash-report.py REPORT` names a report's frames from this
store, with files and lines where it has line tables.

Measured on 11 November 2026 (x86_64, `-g1`): compiles peak at 0.3 GB
(median) to 5.2 GB, JavaScriptCore's LTO link at 22 GB, libWebKit's link at
4 GB; libWebKit carries 1.2 GB of DWARF before stripping.

## Adding a repository

1. Nothing, if the organization runner exists (`runner/register-runner.sh
   --org`, once): it serves every airos-works repository. Otherwise
   `runner/register-runner.sh REPO` (with `gh` logged in as an airos-works
   owner and SSH access to the server; `SUDO_PASSWORD` in the environment).
2. Add `.github/workflows/airos.yml` that calls `app.yml` with the app's
   `build-app-packages.sh` name. Push it over SSH: the gh token cannot write
   workflow files.
3. Add a `build_APP` function to `apps/build-app-packages.sh` (and the app
   to its `main` loop), and the package name to `IMAGE_APPS` in
   `images/build-image.sh`: only the packages listed there go into the
   images, whatever the pool holds, and an image build stops without them.

## Proton Mail Bridge builds

`apps/build-app-packages.sh OUTPUT proton_bridge` expects the checkout at
`$APPS/proton-bridge`. The app fork contains checksum-pinned host generators,
the Haiku Go bootstrap and desktop cross-build scripts. The image builder uses
`apps/bridge.lock.json`; its pin must be reachable from the fork's `master`.
No separate repository runner is required for this core-image build.

Host tools default to `$AIROS_TOOLCHAIN/proton-bridge`; downloads and Go caches
use `$AIROS_CACHE/proton-bridge`. For local development these can be overridden
with `PROTON_BRIDGE_HOST_BUILD`, `PROTON_BRIDGE_CACHE`, and an existing
`PROTON_BRIDGE_GOROOT`. `PROTON_BRIDGE_DEPS` selects a dedicated, disposable
HaikuPorts staging directory; its contents are replaced on each rebuild.

arm64 has no HaikuPorts Qt, gRPC or protobuf. The fork's
`tools/haiku/build-gui-deps.sh` cross-builds the versions HaikuPorts has for
x86_64 (Qt 6.10.3 qtbase, qtdeclarative and qtsvg with HaikuPorts' patches and
the pinned `qt6-haikuplugins` platform plugin; protobuf 3.20.1, abseil,
re2, c-ares and gRPC 1.53.0 as static libraries, with OpenSSL from `DEPS`) into
`$AIROS_TOOLCHAIN/proton-bridge/gui-deps-arm64` (`PROTON_BRIDGE_DEPS`), with a
host Qt of the same version for the code generators; the first build takes
about an hour and later ones reuse it. The package carries that Qt privately:
`apps/ProtonMailBridge/lib`, `plugins` and the QML modules the interface
imports in `qml` (Qt's relocatable prefix and `qt.conf`), so arm64 images
need nothing beyond the GL stack, FreeType, libpng, the base system and
`qsystray`: the Deskbar tray helper the Haiku Qt plugin runs as
`/bin/qsystray`, which HaikuPorts packages for x86_64 only; the arm64 build
makes the same release (5.15.2.14) as its own `qsystray` package, published
with Bridge's.
