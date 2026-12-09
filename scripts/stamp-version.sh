#!/usr/bin/env bash
# Write a release version into the build copy (CI only, never committed):
# the Cargo workspace version (stats.exe reports it) and linux/metadata.json
# "version-name" (GNOME shows it). Usage: scripts/stamp-version.sh 0.2.1
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:?usage: stamp-version.sh X.Y.Z}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "not a version: $version" >&2; exit 1; }
# Only the [workspace.package] version line.
sed -i "/^\[workspace.package\]/,/^\[/ s/^version *= *\".*\"/version = \"$version\"/" Cargo.toml
sed -i "s/\"version-name\": *\"[^\"]*\"/\"version-name\": \"$version\"/" linux/metadata.json
echo "$version" > VERSION
bash scripts/check-version.sh "v$version"
