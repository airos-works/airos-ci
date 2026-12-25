#!/usr/bin/env bash
# publish.sh PACKAGE.hpkg...
#
# Run in the CI checkout of an application repository after a build of its
# default branch:
#   1. replaces the assets of the rolling GitHub release "latest" (a
#      prerelease whose tag is moved to the built commit) with PACKAGEs;
#      Also attaches SHA256SUMS ("HASH  FILE" for each package, named as the
#      package names itself) and, with RELEASE_MINISIGN_KEY, its minisign
#      signature SHA256SUMS.minisig (Summit's updater installs only releases
#      signed with its release key, summit#410);
#   2. rewrites the "Latest builds" section of README.md (between the
#      airos-ci markers; added before the first "## " heading if missing)
#      with links to them, and pushes that as a "[skip ci]" commit.
#
# With AIROS_TARGET set to a Haiku release (r1beta6), PACKAGEs are the build
# for stock Haiku: they go to the release "latest-haiku" and the README's
# "Latest Haiku builds" section (its own markers, after the air/OS section).
#
# Needs GH_TOKEN (the job's GITHUB_TOKEN with contents: write), GITHUB_SHA,
# GITHUB_REPOSITORY and GITHUB_REF_NAME, as set by GitHub Actions.
#
# RELEASE_MINISIGN_KEY: a minisign secret key without a password, on the
# runner (Summit's: airos-summit:/data2/signing/summit-release.key, see the
# README there). SHA256SUMS is signed with the trusted comment
# "REPO release TAG COMMIT DATE" and the signature goes up in the same
# `gh release create`, so the release is never seen without it. Set but
# unreadable, or a signature that does not verify, fails before anything
# is published.
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

[[ $# -gt 0 ]] || die "no packages to publish"
: "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}" "${GITHUB_REF_NAME:?}"
README=${README:-README.md}
short=${GITHUB_SHA:0:7}
date=$(date -u +%Y-%m-%d)
TARGET=${AIROS_TARGET:-airos}
if [[ $TARGET == airos ]]; then
	TAG=latest
	SECTION=latest-builds
	TITLE="Latest air/OS build ($short)"
	COMMIT_TEXT="latest air/OS builds"
	revision_x86=$(cat "$AIROS_SDK/x86_64/revision" 2>/dev/null || echo unknown)
	revision_arm=$(cat "$AIROS_SDK/arm64/revision" 2>/dev/null || echo unknown)
	SDK_TEXT="Haiku SDK: x86_64 $revision_x86, arm64 $revision_arm."
	INSTALL_TEXT='Install on air/OS or Haiku with `pkgman install <file>`.'
	# Packages that require a revision of the system (Summit's: its SDK's) are
	# refused by an older one. The website reads this line (its sync.py).
	needs=$(for package in "$@"; do
		tool=$(. "$AIROS_SDK/x86_64/env.sh" 2>/dev/null && echo "$TOOLS/package/package") || true
		[[ ! -x $tool ]] || "$tool" list -i "$package" | sed -n 's/^[[:space:]]*requires: haiku *>= *[^ ]*\(hrev[0-9_]*\).*/\1/p'
	done | sort -V | tail -n 1)
	[[ -z $needs ]] || SDK_TEXT+=" Needs air/OS $needs or newer: if yours is older, update it first with the System Updater app."
else
	TAG=latest-haiku
	SECTION=haiku-builds
	TITLE="Latest Haiku ${TARGET/r1beta/R1\/beta} build ($short)"
	COMMIT_TEXT="latest Haiku ${TARGET/r1beta/R1\/beta} builds"
	# Per architecture among the packages: what its SDK is for (x86_64: the
	# release; arm64: a nightly, Haiku having no arm64 release).
	sdks=()
	for arch in x86_64 arm64; do
		printf '%s\n' "$@" | grep -q -- "-$arch\.hpkg$" || continue
		sdk=$AIROS_SDK/$(sdk_name "$arch")
		name=$(sed -n 's/^HAIKU_TARGET_NAME="\(.*\)"$/\1/p' "$sdk/env.sh" 2>/dev/null)
		sdks+=("$arch ${name:-the ${TARGET/r1beta/R1\/beta} release} ($(cat "$sdk/revision" 2>/dev/null || echo unknown))")
	done
	SDK_TEXT="Haiku SDK: $(IFS=';'; echo "${sdks[*]}" | sed 's/;/; /g'), not air/OS."
	release=${TARGET/r1beta/R1\/beta}
	INSTALL_TEXT="For a stock Haiku installation, not air/OS: Haiku $release or any later Haiku, including nightlies and other systems built on Haiku (the packages require \`haiku >= ${TARGET/r1beta/r1~beta}\`, not the SDK's hrev). Install the packages together with \`pkgman install ./<file>...\`, which also installs what they need from HaikuPorts (on x86_64; the arm64 packages need nothing more)."
fi

note "release $TAG -> $short"
notes=$(mktemp)
{
	echo "Built by air/OS CI from $short on $date."
	echo
	echo "$SDK_TEXT"
	echo
	echo '| Package | SHA-256 |'
	echo '|---|---|'
	for package in "$@"; do
		echo "| $(basename "$package") | \`$(sha256sum "$package" | cut -d' ' -f1)\` |"
	done
	echo
	echo "$INSTALL_TEXT"
} > "$notes"
sums_dir=$(mktemp -d)
for package in "$@"; do
	echo "$(sha256sum "$package" | cut -d' ' -f1)  $(basename "$package")"
done > "$sums_dir/SHA256SUMS"
signed=()
if [[ -n ${RELEASE_MINISIGN_KEY:-} ]]; then
	[[ -r $RELEASE_MINISIGN_KEY ]] || die "release key $RELEASE_MINISIGN_KEY is not readable"
	command -v minisign >/dev/null || die "minisign is not installed (RELEASE_MINISIGN_KEY is set)"
	minisign -S -s "$RELEASE_MINISIGN_KEY" -m "$sums_dir/SHA256SUMS" \
		-t "${GITHUB_REPOSITORY##*/} release $TAG ${GITHUB_SHA:0:10} $(date -u +%Y-%m-%dT%H:%MZ)" >/dev/null
	minisign -R -s "$RELEASE_MINISIGN_KEY" -p "$sums_dir/key.pub" >/dev/null
	minisign -V -q -p "$sums_dir/key.pub" -m "$sums_dir/SHA256SUMS" || die "the signature of SHA256SUMS does not verify"
	signed=("$sums_dir/SHA256SUMS.minisig")
	{
		echo
		echo "\`SHA256SUMS.minisig\` is the [minisign](https://jedisct1.github.io/minisign/) signature of \`SHA256SUMS\`, public key \`$(sed -n 2p "$sums_dir/key.pub")\`."
	} >> "$notes"
	note "SHA256SUMS signed ($(sed -n 2p "$sums_dir/key.pub"))"
fi
# The commit to tag. GitHub refuses the workflow token a tag on a commit whose
# workflow files differ from the default branch's ("HTTP 403: Resource not
# accessible by integration"), which happens when .github/workflows changed on
# main while this build waited or ran. A draft release on a probe tag finds
# that out before the old release is deleted; then the release is tagged at
# the default branch's head instead (its notes still name the built commit).
release_target() {
	local repo=$1 probe id branch
	probe="publish-probe-${GITHUB_RUN_ID:-0}-$$"
	if id=$(gh api -X POST "repos/$repo/releases" -f tag_name="$probe" -f target_commitish="$GITHUB_SHA" \
		-F draft=true --jq .id 2>/dev/null); then
		gh api -X DELETE "repos/$repo/releases/$id" >/dev/null 2>&1 || true
		echo "$GITHUB_SHA"
		return
	fi
	branch=$(gh api "repos/$repo" --jq .default_branch)
	gh api "repos/$repo/commits/$branch" --jq .sha
	echo "release: the workflow token may not tag ${GITHUB_SHA:0:7} (workflow files changed on $branch since); tagging $branch's head" >&2
}
target=$(release_target "$GITHUB_REPOSITORY")
# Recreate the release so the tag follows the built commit and old assets go.
gh release delete "$TAG" --cleanup-tag --yes >/dev/null 2>&1 || true
gh release create "$TAG" --prerelease --target "$target" \
	--title "$TITLE" --notes-file "$notes" "$@" "$sums_dir/SHA256SUMS" "${signed[@]}"
rm -rf "$notes" "$sums_dir"

# The asset names as GitHub stored them (it may rewrite characters such as ~).
assets=$(gh release view "$TAG" --json assets --jq '.assets[] | "\(.name)\t\(.url)"')

note "README section"
# Writes this build's section into $README, wherever the checkout stands.
write_readme() {
python3 - "$README" "$GITHUB_REPOSITORY" "$short" "$date" "$SDK_TEXT" "$INSTALL_TEXT" "$assets" \
	"$TARGET" "$TAG" "$SECTION" <<'EOF'
import re, sys
readme, repo, short, date, sdk_text, install_text, assets, target, tag, section = sys.argv[1:11]
start, end = f'<!-- airos-ci:{section}:start -->', f'<!-- airos-ci:{section}:end -->'
rows = []
for line in assets.splitlines():
    if not line.strip():
        continue
    name, url = line.split('\t')
    if not name.endswith('.hpkg'):
        continue
    arch = 'x86_64' if name.endswith('x86_64.hpkg') else 'arm64' if name.endswith('arm64.hpkg') else '?'
    rows.append((arch, name, url))
rows.sort()
if target == 'airos':
    heading = '## Latest builds'
    install = ('Install with `pkgman install <file>`. '
               + sdk_text)
else:
    heading = '## Latest Haiku builds'
    install = install_text + ' ' + sdk_text
block = [start, heading, '',
         f'Built automatically by air/OS CI from commit `{short}` on {date} '
         f'([all files](https://github.com/{repo}/releases/tag/{tag})).', '',
         '| Architecture | Package |', '|---|---|']
block += [f'| {arch} | [{name}]({url}) |' for arch, name, url in rows]
block += ['', install, end]
text = open(readme).read()
new = '\n'.join(block)
airos_end = '<!-- airos-ci:latest-builds:end -->'
if start in text and end in text:
    text = re.sub(re.escape(start) + r'.*?' + re.escape(end), lambda m: new, text, flags=re.S)
elif target != 'airos' and airos_end in text:
    text = text.replace(airos_end, airos_end + '\n\n' + new, 1)
else:
    m = re.search(r'^## ', text, flags=re.M)
    if m:
        text = text[:m.start()] + new + '\n\n' + text[m.start():]
    else:
        text = text.rstrip('\n') + '\n\n' + new + '\n'
open(readme, 'w').write(text)
EOF
}

ci_git() { git -c user.name="air/OS CI" -c user.email="airos-ci@users.noreply.github.com" "$@"; }
for attempt in 1 2 3 4 5; do
	write_readme
	if git diff --quiet -- "$README"; then
		echo "README unchanged"
		exit 0
	fi
	ci_git commit -q -m "README: $COMMIT_TEXT ($short) [skip ci]" -- "$README"
	if git push -q origin "HEAD:$GITHUB_REF_NAME"; then
		echo "README pushed"
		exit 0
	fi
	# Someone pushed meanwhile, often the README of the other build (stock
	# Haiku or air/OS), whose section sits next to this one: a rebase of this
	# commit then conflicted and the job failed. Start again from theirs.
	git fetch -q origin "$GITHUB_REF_NAME"
	git reset -q --hard FETCH_HEAD
	sleep $((attempt * 2))
done
die "could not push the README update"
