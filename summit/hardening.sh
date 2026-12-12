# Source with SYSROOT set (an SDK's): the hardening flags of what Summit's
# packages carry, built here (summit#458): the engine (Summit's
# engine/arm64/rpi4-gl/init-cache-rtc.cmake takes the FORTIFY level from
# summit/build-engine.sh), the libraries of summit/build-deps.sh, the browser
# and libWebKitLegacy (apps/build-app-packages.sh). summit/check-hardening.py
# checks the packaged binaries for them.
#
# - the stack protector (libroot has the guard and __stack_chk_fail);
# - -z relro -z now: the relocated data is made read-only after loading
#   (air/OS's runtime_loader since haiku 4236e95d9f; an older one or stock
#   Haiku's ignores it), and DT_BIND_NOW, which is how Haiku's loader binds
#   anyway unless LD_BIND_LAZY is set;
# - -z noexecstack: Haiku's GCC marks no object for a non-executable stack, so
#   every program was marked RWE (Haiku never ran stacks executable);
# - _FORTIFY_SOURCE=3, only where the SDK's libroot has the __*_chk functions
#   (air/OS's from haiku 4236e95d9f, with headers/posix/fortify): stock Haiku's
#   has none and could not load a binary that imports them. The air/OS
#   packages require the SDK's revision or later (SUMMIT_HAIKU_REQUIRES), so
#   an older air/OS gets the new libroot with them; the stock Haiku packages
#   require only the release (r1~beta6) and are never built with FORTIFY.
SUMMIT_FORTIFY_SOURCE=0
[[ ! -f $SYSROOT/boot/system/develop/headers/posix/fortify/fortify.h ]] || SUMMIT_FORTIFY_SOURCE=3
SUMMIT_HARDEN_CFLAGS="-fstack-protector-strong"
((SUMMIT_FORTIFY_SOURCE == 0)) || SUMMIT_HARDEN_CFLAGS+=" -D_FORTIFY_SOURCE=$SUMMIT_FORTIFY_SOURCE"
SUMMIT_HARDEN_LDFLAGS="-Wl,-z,relro,-z,now,-z,noexecstack"
