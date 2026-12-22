#! /usr/bin/env nix-shell
#!nix-shell -i bash -p bash curl gawk gnugrep gnused jq nix nix-prefetch nix-prefetch-scripts common-updater-scripts

# Script to automatically fetch latest vscode

set -eou pipefail

version="${1:-}"

currentVersion=$(nix eval --raw -f . vscode.version)

if [[ -n "$version" ]]; then
  latestVersion="$version"
else
  githubApiHeaders=()
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    githubApiHeaders=(-H "Authorization: Bearer $GITHUB_TOKEN")
  fi
  releases=$(curl --fail --silent --show-error --retry 3 "${githubApiHeaders[@]}" \
    https://api.github.com/repos/Microsoft/vscode/releases)
  latestVersion=$(jq --raw-output \
    '.[] | select(.prerelease == false) | .tag_name | select(test("^[0-9]+\\.[0-9]+(\\.[0-9]+)?$"))' \
    <<< "$releases" | sort -V | tail -n1)
  if ! [[ "$latestVersion" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Error: Invalid version from GitHub API: $latestVersion"
    exit 1
  fi
fi

echo "target   version: $latestVersion"
echo "current version: $currentVersion"

# The download service treats a missing patch version as zero.
if [[ "$latestVersion" == "$currentVersion" ||
  "$latestVersion" == "$currentVersion.0" ||
  "$currentVersion" == "$latestVersion.0" ]]; then
  echo "package is up-to-date"
  exit 0
fi

minVersion=$(printf '%s\n' "$currentVersion" "$latestVersion" | sort -V | head -n1)
if [[ "$minVersion" == "$latestVersion" ]]; then
  echo "Error: target version '$latestVersion' is less than current version '$currentVersion'"
  exit 1
fi

update-source-version vscode $latestVersion

systems=$(nix eval --json -f . vscode.meta.platforms | jq --raw-output '.[]')
for system in $systems; do
  url=$(nix eval --raw -f . vscode.src.url --system "$system")
  sourceHash=$(nix-prefetch-url "$url")
  hash=$(nix --extra-experimental-features nix-command hash convert --to sri --hash-algo sha256 "$sourceHash")
  update-source-version vscode "$latestVersion" "$hash" --system="$system" --ignore-same-version --ignore-same-hash
done

# GitHub release tags can differ from the commit embedded in the published binaries.
# Use the same normalized release version as the desktop download.
downloadVersion=$(nix eval --raw -f . vscode.version --apply '(import ./lib).versions.pad 3')
rev=$(curl --fail --silent --show-error \
  "https://update.code.visualstudio.com/api/versions/$downloadVersion/linux-x64/stable" \
  | jq --exit-status --raw-output --arg version "$downloadVersion" \
    'select(.productVersion == $version) | .version | select(type == "string" and test("^[0-9a-f]{40}$"))')
serverSourceHash=$(nix-prefetch-url "https://update.code.visualstudio.com/commit:$rev/server-linux-x64/stable")
vscodeServerHash=$(nix --extra-experimental-features nix-command hash convert --to sri --hash-algo sha256 "$serverSourceHash")
update-source-version vscode "$rev" "$vscodeServerHash" --version-key=rev --source-key=vscodeServer.src --ignore-same-version --ignore-same-hash

echo ""
echo "Update complete! To test the changes:"
echo "  1. Close any running VS Code instances"
echo "  2. Run: NIXPKGS_ALLOW_UNFREE=1 nix run -f . vscode"
