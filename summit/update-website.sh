#!/usr/bin/env bash
# update-website.sh OWNER/REPO
#
# Run after apps/publish.sh in a Summit build: brings the download page of
# Summit's website (airos-works/summit-website, summitbrowser.works) up to the
# releases just published.
#
# publish.sh recreates the rolling releases, so the files of the build before
# are gone the moment it runs, and every link the site had to them is dead.
# The site reads the releases when it is built (its scripts/sync.py writes
# data/releases.json) and deploys on a push to its main branch. This runs that
# script in a clone, checks the site still builds, and pushes the new snapshot:
# the push is what deploys the site.
#
# WEBSITE_DEPLOY_KEY is the private half of a deploy key with write access to
# OWNER/REPO (the job's own GITHUB_TOKEN reaches only the repository it runs
# in, and a push made with it would not start the site's workflow anyway).
# GH_TOKEN reads the releases; GITHUB_SHA is the commit just published.
# WEBSITE_RELEASE names the rolling release that commit was published to
# (default "latest", the air/OS packages; the stock Haiku job of summit.yml
# passes "latest-haiku", Summit's Android build
# "latest-android", its Linux build "latest-linux", its Windows build
# "latest-windows").
set -euo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/env.sh"

repo=${1:?usage: update-website.sh OWNER/REPO}
: "${GITHUB_SHA:?}"
[[ -n ${WEBSITE_DEPLOY_KEY:-} ]] \
	|| die "no deploy key for $repo (the caller's website-deploy-key secret is empty): its download links are stale"
short=${GITHUB_SHA:0:7}
release=${WEBSITE_RELEASE:-latest}
case $release in
	latest) label="Summit $short" ;;
	latest-haiku) label="Summit for Haiku $short" ;;
	latest-android) label="Summit for Android $short" ;;
	latest-linux) label="Summit for Linux $short" ;;
	*) label="Summit $short ($release)" ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(umask 077; printf '%s\n' "$WEBSITE_DEPLOY_KEY" > "$work/key")
# GitHub's host keys (https://api.github.com/meta), so the push trusts nothing
# the runner's account happens to have. Port 443 is for networks without 22.
cat > "$work/known_hosts" <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
[ssh.github.com]:443 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
EOF
export GIT_SSH_COMMAND="ssh -F /dev/null -i $work/key -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o HostKeyAlgorithms=ssh-ed25519 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$work/known_hosts -o ConnectTimeout=20"

note "website $repo -> $short ($release)"
site=$work/site
git clone -q --depth 1 "git@github.com:$repo.git" "$site" 2>"$work/clone.log" \
	|| git clone -q --depth 1 "ssh://git@ssh.github.com:443/$repo.git" "$site" \
	|| { cat "$work/clone.log" >&2; die "could not clone $repo with the deploy key"; }
cd "$site"
branch=$(git rev-parse --abbrev-ref HEAD)

ci_git() { git -c user.name="air/OS CI" -c user.email="airos-ci@users.noreply.github.com" "$@"; }
for attempt in 1 2 3 4 5; do
	# --commit: fail unless the release it reads is this build's (the API can
	# lag a release made seconds ago), rather than commit the one before.
	if python3 scripts/sync.py --strict --commit "$GITHUB_SHA" --release "$release"; then
		if git diff --quiet -- data/releases.json; then
			echo "website has $short ($release) already"
			exit 0
		fi
		# What the site's own workflow runs before it deploys: a snapshot the
		# pages cannot be built from stays out of its main branch.
		python3 scripts/build.py > /dev/null
		python3 scripts/check.py
		ci_git commit -q -m "Downloads: $label" -- data/releases.json
		if git push -q origin "HEAD:$branch"; then
			echo "website pushed: $(git rev-parse --short HEAD), the site deploys from it"
			exit 0
		fi
		# Someone pushed to the site meanwhile: start again from theirs.
		git fetch -q origin "$branch"
		git reset -q --hard FETCH_HEAD
	fi
	sleep $((attempt * 5))
done
die "could not update $repo: its download links are stale (run its 'Build and deploy' workflow by hand)"
