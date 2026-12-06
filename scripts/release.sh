#!/usr/bin/env bash
# Publishes a release from this machine (spec 12.9, F-1508): the ZIP that servers update from,
# built from the tag's files, and release.json (F-1519), as a GitHub release — a Pre-release
# for an RC version (vX.Y.Z-rc.N).
#
#   scripts/release.sh vX.Y.Z             # or vX.Y.Z-rc.N
#   scripts/release.sh vX.Y.Z --dry-run   # builds and lists the ZIP, publishes nothing
#
# What it checks first, stopping at the first that fails: the version's form, a clean working
# tree checked out at the tag, the tag pushed to origin (same commit), mix.exs's version, the
# CI run (Linux x64) for the tag's commit passed, and no release of that tag yet.
#
# The ZIP holds the tag's files only (`git archive`: never .env.prod, databases, backups or
# anything uncommitted), with the same files left out as the GitHub workflow that built
# releases up to v0.2.26 (docs, tests, the spec), plus the sqlite-vec extension for Apple silicon, release.json
# and RELEASE_MANIFEST. Nothing is compiled: a server builds the release when it updates.
set -euo pipefail

SQLITE_VEC_URL="https://github.com/asg017/sqlite-vec/releases/download/v0.1.9/sqlite-vec-0.1.9-loadable-macos-aarch64.tar.gz"

die() {
  echo "release.sh: $*" >&2
  exit 1
}

TAG="${1:-}"
DRY_RUN=0
[ "${2:-}" = "--dry-run" ] && DRY_RUN=1
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] ||
  die "usage: scripts/release.sh vX.Y.Z (or vX.Y.Z-rc.N)"
VERSION="${TAG#v}"
case "$VERSION" in
  *-*) PRERELEASE=1 ;;
  *) PRERELEASE=0 ;;
esac

cd "$(dirname "$0")/.."
command -v gh >/dev/null || die "gh (GitHub CLI) is needed"

# --- Checks ------------------------------------------------------------------------------------
[ -z "$(git status --porcelain)" ] || die "the working tree has uncommitted changes"
TAG_SHA="$(git rev-parse -q --verify "${TAG}^{commit}")" || die "no tag ${TAG} here"
[ "$(git rev-parse HEAD)" = "$TAG_SHA" ] || die "HEAD is not ${TAG} (check out the tag's commit)"

MIX_VER="$(git show "${TAG}:mix.exs" | sed -n 's/^[[:space:]]*version: "\([^"]*\)".*/\1/p' | head -n 1)"
[ "$MIX_VER" = "$VERSION" ] || die "mix.exs says ${MIX_VER}, the tag ${VERSION}"

if [ "$DRY_RUN" = 0 ]; then
  REMOTE_SHA="$(git ls-remote origin "refs/tags/${TAG}^{}" | cut -f1)"
  [ -n "$REMOTE_SHA" ] || REMOTE_SHA="$(git ls-remote origin "refs/tags/${TAG}" | cut -f1)"
  [ "$REMOTE_SHA" = "$TAG_SHA" ] || die "push the tag first (git push origin ${TAG})"

  CI_OK="$(gh run list --workflow ci.yml --commit "$TAG_SHA" --json conclusion \
    -q '[.[] | select(.conclusion == "success")] | length')"
  [ "${CI_OK:-0}" -gt 0 ] ||
    die "no passing CI (Linux x64) run for ${TAG_SHA:0:7} (wait for it, or: gh workflow run ci.yml)"

  if gh release view "$TAG" >/dev/null 2>&1; then die "${TAG} is already released"; fi
fi

# --- Build -------------------------------------------------------------------------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SRC="$TMP/src"
mkdir -p "$SRC"
git archive --format=tar "$TAG" | tar -x -C "$SRC"

# release.json from the tag's mix.exs and release-requirements.json (the tree is the tag's)
mix ask_drive.release_json --out "$SRC/release.json" >/dev/null
echo "release.json: $(tr -d '\n ' <"$SRC/release.json")"

mkdir -p "$SRC/priv/sqlite_vec"
curl -fsSL -o "$TMP/sqlite-vec.tar.gz" "$SQLITE_VEC_URL"
tar -xzf "$TMP/sqlite-vec.tar.gz" -C "$TMP"
[ -f "$TMP/vec0.dylib" ] || die "the sqlite-vec download has no vec0.dylib"
cp "$TMP/vec0.dylib" "$SRC/priv/sqlite_vec/vec0.dylib"

ARCHIVE="ask-drive-v${VERSION}.zip"
(
  cd "$SRC"
  zip -qr "$TMP/$ARCHIVE" . \
    -x "*.git*" \
    -x "_build/*" \
    -x "deps/*" \
    -x "*.db*" \
    -x ".env*" \
    -x "tmp/*" \
    -x "log/*" \
    -x ".runtime/*" \
    -x "ask-drive-spec.md" \
    -x "ask-drive-todo.md" \
    -x "AGENTS.md" \
    -x "docs/*" \
    -x "test/*" \
    -x "*.DS_Store" \
    -x ".formatter.exs" \
    -x "setup_code" \
    -x "ollama_needed"

  # runtime files of an install must never ship (a setup code once did, up to v0.1.12)
  # (the listing is taken first: grep -q stopping early would fail the pipe under pipefail)
  LISTING="$(unzip -Z1 "$TMP/$ARCHIVE")"
  if grep -qxE "setup_code|ollama_needed" <<<"$LISTING"; then
    die "the archive contains a runtime file (setup_code / ollama_needed)"
  fi

  # the list of files in this release, so a ZIP update can remove files a release dropped
  unzip -Z1 "$TMP/$ARCHIVE" | grep -v '/$' | LC_ALL=C sort >RELEASE_MANIFEST
  zip -q "$TMP/$ARCHIVE" RELEASE_MANIFEST
)
LISTING="$(unzip -Z1 "$TMP/$ARCHIVE")"
grep -qx "release.json" <<<"$LISTING" || die "release.json is missing from the ZIP"
grep -qx "RELEASE_MANIFEST" <<<"$LISTING" || die "RELEASE_MANIFEST is missing from the ZIP"
grep -qx "priv/sqlite_vec/vec0.dylib" <<<"$LISTING" || die "vec0.dylib is missing from the ZIP"
echo "${ARCHIVE}: $(unzip -Z1 "$TMP/$ARCHIVE" | grep -vc '/$') files, $(du -h "$TMP/$ARCHIVE" | cut -f1)"

if [ "$DRY_RUN" = 1 ]; then
  unzip -Z1 "$TMP/$ARCHIVE" | grep -v '/$' | LC_ALL=C sort
  echo "Dry run: nothing published."
  exit 0
fi

# --- Publish -----------------------------------------------------------------------------------
FLAGS=(--verify-tag --title "AskDrive v${VERSION}" --generate-notes)
[ "$PRERELEASE" = 1 ] && FLAGS+=(--prerelease)
gh release create "$TAG" "$TMP/$ARCHIVE" "$SRC/release.json" "${FLAGS[@]}"

echo "Published ${TAG}$([ "$PRERELEASE" = 1 ] && echo " (Pre-release)")."
