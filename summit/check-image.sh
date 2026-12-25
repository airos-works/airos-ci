#!/usr/bin/env bash
# summit/check-image.sh [--require]
#
# Whether Summit's x86_64 air/OS packages can be installed on the newest
# published air/OS image. They require at least the Haiku revision of the SDK
# they are built with, and the check before publishing installs them in a
# virtual machine of that image (summit.yml), so an SDK newer than every image
# (an image build that failed after making its SDK) stops the release.
#
# Compares the two and says so in a sentence: as a warning at the start of a
# run, hours before the check; as an error, exit 1, with --require. GH_TOKEN
# reads the image releases and the Haiku history.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

HAIKU=airos-works/haiku
level=warning
[[ ${1:-} != --require ]] || level=error

sdk=$(< "$AIROS_SDK/x86_64/revision")
[[ $sdk =~ ^(hrev[0-9]+)-([0-9]+)-g([0-9a-f]+)$ ]] || die "the x86_64 SDK's revision is '$sdk', not hrevN-COUNT-gCOMMIT"
base=${BASH_REMATCH[1]} count=${BASH_REMATCH[2]} sdk_commit=${BASH_REMATCH[3]}
tag=$(gh release list -R "$HAIKU" --limit 100 --json tagName \
	--jq '[.[].tagName | select(startswith("image-x86_64-"))][0] // empty')
[[ -n $tag ]] || die "$HAIKU has no x86_64 image"
read -r status ahead < <(gh api "repos/$HAIKU/compare/${tag##*-}...$sdk_commit" --jq '"\(.status) \(.ahead_by)"')
case $status in
	identical | behind)
		echo "The newest published air/OS image, $tag, has the SDK's Haiku ($sdk) or a later one." ;;
	ahead)
		image="$base-$((count - ahead))-g${tag##*-}"
		echo "::$level title=The newest air/OS image is too old::The SDK has Haiku $sdk, the newest published image ($tag) only $image. Packages built with this SDK cannot be installed on that image, so they cannot be checked, and air/OS is not published until an image of $sdk or later is."
		[[ $level != error ]] || exit 1 ;;
	*)
		echo "::$level title=The newest air/OS image is of another history::The SDK has Haiku $sdk, the newest published image ($tag) is not on the same line of commits ($status). Packages built with this SDK may not install on it."
		[[ $level != error ]] || exit 1 ;;
esac
