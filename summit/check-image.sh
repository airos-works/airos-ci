#!/usr/bin/env bash
# summit/check-image.sh [PACKAGES.txt]
#
# Whether Summit's x86_64 air/OS packages can be installed on the newest
# published air/OS image. They require at least the Haiku revision of the SDK
# they were built with, and the check before publishing installs them in a
# virtual machine of that image (summit.yml). An SDK can be newer than every
# image: after an image build that failed later on, for hours or days.
#
# At the start of a run, without PACKAGES.txt: compares the SDK with the
# newest image and warns.
#
# Before the check, with the list of the built packages: takes what they
# require themselves. When the image is too old for that, the check runs on
# the SDK's own Haiku package instead: its path goes into CHECK_HAIKU in
# GITHUB_ENV (tools/haiku-vm/test-extension-handshake.py --haiku), once its
# checksum, its version and the packages' requirement agree. Otherwise it
# fails, and air/OS is not published.
#
# GH_TOKEN reads the image releases.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

IMAGES=airos-works/haiku
SDK=$AIROS_SDK/x86_64

# hrevN COUNT of "hrevN-COUNT-gCOMMIT" (a revision) or "r1~beta6_hrevN_COUNT" (a package's version)
revision() {
	if [[ $1 =~ hrev([0-9]+)([-_]([0-9]+))? ]]; then
		echo "${BASH_REMATCH[1]} ${BASH_REMATCH[3]:-0}"
	else
		echo "0 0" # any revision of a release: "r1~beta6"
	fi
}
# newer A B: A is a later revision than B
newer() {
	local a b
	read -r -a a < <(revision "$1")
	read -r -a b < <(revision "$2")
	((a[0] > b[0] || (a[0] == b[0] && a[1] > b[1])))
}
problem() {
	echo "::error title=The newest air/OS image is too old::$1 air/OS is not published."
	exit 1
}

sdk=$(< "$SDK/revision")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tag=$(gh release list -R "$IMAGES" --limit 100 --json tagName \
	--jq '[.[].tagName | select(startswith("image-x86_64-"))][0] // empty')
[[ -n $tag ]] || die "$IMAGES has no x86_64 image"
gh release download "$tag" -R "$IMAGES" -D "$work" -p manifest.json
image=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["haiku"]["revision"])' "$work/manifest.json")

if [[ $# == 0 ]]; then
	if newer "$sdk" "$image"; then
		echo "::warning title=The newest air/OS image is too old::The SDK has Haiku $sdk, the newest published image ($tag) only $image. This build of Summit will not install on that image: it needs a system update first. It is checked on the SDK's own Haiku."
	else
		echo "The newest published air/OS image, $tag ($image), has the SDK's Haiku ($sdk) or a later one."
	fi
	exit 0
fi

. "$SDK/env.sh"
package_info() { "$TOOLS/package/package" list -i "$1"; }
needed=
while read -r file; do
	[[ $file == *-x86_64.hpkg ]] || continue
	asks=$(package_info "$file" | sed -n 's/^[[:space:]]*requires: haiku *>= *//p')
	[[ -z $asks ]] || { [[ -n $needed ]] && ! newer "$asks" "$needed"; } || needed=$asks
done < "$1"
[[ -n $needed ]] || die "no x86_64 package of $1 requires haiku"
if ! newer "$needed" "$image"; then
	echo "The packages need Haiku $needed; the newest published air/OS image, $tag, has $image."
	exit 0
fi

old="The packages need Haiku $needed, the newest published image ($tag) has only $image"
[[ -f $SDK/haiku.hpkg && -f $SDK/haiku.hpkg.sha256 ]] \
	|| problem "$old, and the SDK keeps no Haiku package to check them on."
[[ $(sha256sum < "$SDK/haiku.hpkg" | cut -d' ' -f1) == "$(cut -d' ' -f1 "$SDK/haiku.hpkg.sha256")" ]] \
	|| problem "$old, and the SDK's Haiku package does not have the checksum written next to it."
has=$(package_info "$SDK/haiku.hpkg" | sed -n 's/^[[:space:]]*version: //p')
[[ $(revision "$has") == "$(revision "$sdk")" ]] \
	|| problem "$old, and the SDK's Haiku package is $has, not the SDK's $sdk."
! newer "$needed" "$has" \
	|| problem "$old, and the SDK's Haiku package is older too ($has)."
echo "::warning title=The newest air/OS image is too old::$old. They are checked on the SDK's own Haiku, and install only after a system update to that revision or a later one."
echo "CHECK_HAIKU=$SDK/haiku.hpkg" >> "${GITHUB_ENV:-/dev/stdout}"
