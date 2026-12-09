#!/usr/bin/env bash
# Decide whether a commit gets a release, and its version.
#
#   scripts/next-version.sh <commit>          prints e.g. "release 0.2.1" or "skip"
#   scripts/next-version.sh --compute <VERSION> <latest-tag-or-empty>
#                                              prints only the version (for tests)
#
# VERSION holds MAJOR.MINOR.PATCH. When the latest tag has the same
# MAJOR.MINOR, the next release is that tag's patch + 1 (v0.2.0, v0.2.1, ...),
# so patch numbers never need editing. Otherwise VERSION itself is used: that
# is how a deliberate new minor or major starts.
#
# A commit that changes nothing in the apps since the latest tag (docs, the
# website) is skipped.
set -euo pipefail

compute() {
    local base="$1" latest="${2#v}"
    local major minor patch
    IFS=. read -r major minor patch <<< "$base"
    if [ -n "$latest" ]; then
        local lmajor lminor lpatch
        IFS=. read -r lmajor lminor lpatch <<< "${latest%%-*}"
        if [ "$lmajor.$lminor" = "$major.$minor" ]; then
            # Never go below what VERSION asks for.
            local next=$((lpatch + 1))
            [ "$next" -lt "$patch" ] && next=$patch
            echo "$major.$minor.$next"
            return
        fi
    fi
    echo "$major.$minor.$patch"
}

if [ "${1:-}" = "--compute" ]; then
    compute "$2" "${3:-}"
    exit 0
fi

cd "$(dirname "$0")/.."
commit="${1:-HEAD}"
base=$(tr -d '[:space:]' < VERSION)
# Latest release tag reachable from this commit (vX.Y.Z only, no pre-releases).
latest=$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' --exclude '*-*' "$commit" 2>/dev/null || true)

APP_PATHS=(core windows linux install.sh install.ps1 uninstall.ps1 Cargo.toml Cargo.lock VERSION)
if [ -n "$latest" ] && git diff --quiet "$latest" "$commit" -- "${APP_PATHS[@]}"; then
    echo "skip"
    exit 0
fi
echo "release $(compute "$base" "$latest")"
