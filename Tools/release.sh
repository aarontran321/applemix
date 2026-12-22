#!/usr/bin/env bash
#
# Cuts an OrchardMix release in one command.
#
#   Tools/release.sh           # patch bump: 0.1.0 -> 0.1.1
#   Tools/release.sh minor     # 0.1.1 -> 0.2.0
#   Tools/release.sh major     # 0.2.0 -> 1.0.0
#   Tools/release.sh 0.1.0     # explicit version
#
# Day to day, just commit to main and add a line under "## [Unreleased]" in
# CHANGELOG.md. Run this when you want people to get what has piled up.
#
# What it does: checks the tree, runs the tests, sets the version in
# Resources/Info.plist and the Homebrew cask, turns [Unreleased] into the dated
# version heading, commits, tags vX.Y.Z and pushes. It builds and publishes
# nothing itself: the tag starts .github/workflows/release.yml, which builds,
# signs, checks and publishes the release on GitHub.
#
# An explicit version may equal the current one only while its tag doesn't
# exist yet, which is how the first release (0.1.0) is cut.

set -euo pipefail

cd "$(dirname "$0")/.."

REPO="aarontran321/orchardmix"
PLIST="Resources/Info.plist"
CASK="Casks/orchardmix.rb"
BUMP="${1:-patch}"

die() { echo "release: $*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }

# Succeeds when version $1 is newer than $2 (both X.Y.Z).
newer() {
    local a b i
    IFS=. read -ra a <<<"$1"
    IFS=. read -ra b <<<"$2"
    for i in 0 1 2; do
        ((a[i] > b[i])) && return 0
        ((a[i] < b[i])) && return 1
    done
    return 1
}

# --- Preconditions ---------------------------------------------------------

[[ "$(git branch --show-current)" == "main" ]] || die "not on main"
[[ -z "$(git status --porcelain)" ]] || die "working tree is not clean; commit first"
git fetch -q origin main --tags
[[ "$(git merge-base HEAD origin/main)" == "$(git rev-parse origin/main)" ]] \
    || die "origin/main has commits you do not; pull first"

CURRENT="$(plist 'Print :CFBundleShortVersionString')"
BUILD="$(plist 'Print :CFBundleVersion')"
[[ "$CURRENT" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$PLIST has version $CURRENT, expected X.Y.Z"
IFS=. read -r MAJ MIN PAT <<<"$CURRENT"
case "$BUMP" in
    patch) VERSION="$MAJ.$MIN.$((PAT + 1))" ;;
    minor) VERSION="$MAJ.$((MIN + 1)).0" ;;
    major) VERSION="$((MAJ + 1)).0.0" ;;
    [0-9]*.[0-9]*.[0-9]*) VERSION="$BUMP" ;;
    *) die "argument must be patch, minor, major or X.Y.Z" ;;
esac
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$VERSION is not X.Y.Z"
TAG="v$VERSION"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null \
    || [[ -n "$(git ls-remote --tags origin "refs/tags/$TAG")" ]]; then
    die "$TAG already exists"
fi
[[ "$VERSION" == "$CURRENT" ]] || newer "$VERSION" "$CURRENT" \
    || die "$VERSION is older than the current $CURRENT"

NOTES_BODY="$(awk '/^## \[Unreleased\]/{f=1;next} /^## \[/{f=0} f' CHANGELOG.md | sed '/./,$!d')"
[[ -n "${NOTES_BODY//[[:space:]]/}" ]] || die "CHANGELOG.md has nothing under ## [Unreleased]"

# The release workflow tests again on a clean machine; this is an early warning
# about the last CI run on this commit. Advisory, since the API may be private.
HEAD_SHA="$(git rev-parse HEAD)"
CI="$(curl -fsS "https://api.github.com/repos/$REPO/actions/workflows/ci.yml/runs?head_sha=$HEAD_SHA&status=completed&per_page=1" 2>/dev/null \
      | grep -m1 '"conclusion"' | sed -E 's/.*"conclusion": *"?([a-z_]+)"?.*/\1/' || true)"
case "$CI" in
    success) echo "CI passed on $HEAD_SHA" ;;
    skipped) echo "CI skipped $HEAD_SHA (a merged pull request or a release); the release workflow tests it" ;;
    "") echo "release: couldn't read a CI result for $HEAD_SHA; continuing" >&2 ;;
    *) die "CI concluded '$CI' on $HEAD_SHA; fix it first" ;;
esac

echo "Releasing $CURRENT -> $VERSION"

# --- Test, bump, commit ----------------------------------------------------

if [[ -d Tests ]]; then
    swift test || die "tests failed"
else
    swift build || die "build failed"
fi

undo() { git checkout -- "$PLIST" CHANGELOG.md "$CASK"; die "$*"; }

# Same version (the first release): keep the build number that ships with it.
if [[ "$VERSION" != "$CURRENT" ]]; then
    plist "Set :CFBundleShortVersionString $VERSION"
    plist "Set :CFBundleVersion $((BUILD + 1))"
fi

TODAY="$(date +%Y-%m-%d)"
sed -i '' "s/^## \[Unreleased\]\$/## [Unreleased]\\
\\
## [$VERSION] — $TODAY/" CHANGELOG.md
grep -q "^## \[$VERSION\] — $TODAY\$" CHANGELOG.md || undo "could not date CHANGELOG.md"

sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/" "$CASK"
grep -q "^  version \"$VERSION\"\$" "$CASK" || undo "could not update $CASK"

MSG="chore: release $VERSION"
git add "$PLIST" CHANGELOG.md "$CASK"
git commit -q -m "$MSG" || undo "commit failed"

# Releases carry no co-author or tool attribution. Checked on the commit as
# written, so nothing a hook or template added can slip through.
if git log -1 --format='%an%n%ae%n%cn%n%ce%n%B' | grep -qiE 'claude|anthropic|cursor|grok|co-authored-by|generated with'; then
    git reset -q --soft HEAD~1
    die "release commit carries attribution; left staged for you to inspect"
fi
if grep -qiE 'claude|anthropic|cursor|grok|co-authored-by|generated with' <<<"$NOTES_BODY"; then
    git reset -q --soft HEAD~1
    die "release notes carry attribution; left staged for you to inspect"
fi

# --- Tag and push ----------------------------------------------------------

git tag -a "$TAG" -m "OrchardMix $VERSION"
git push -q origin main
git push -q origin "$TAG"

echo "Tagged $TAG and pushed. GitHub Actions now builds, signs and publishes it:"
echo "  https://github.com/$REPO/actions/workflows/release.yml"
echo "When it finishes: https://github.com/$REPO/releases/tag/$TAG"
