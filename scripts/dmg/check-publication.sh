#!/bin/bash
# Local checks only. Refuse to publish a preview, a stale image or uncommitted code.
set -euo pipefail
stage=${1:?Specify the release staging directory}
version=${2:?Specify a version}
image=${3:?Specify the verified DMG}
fail() { echo "$*" >&2; exit 1; }

[[ $(git branch --show-current) == main ]] || fail "Publish only from main."
status=$(git status --porcelain)
[[ -z $status ]] || fail "Commit the reviewed changes and rebuild from a clean tree."
[[ -f $stage/source && $(cat "$stage/source") == "$(git rev-parse HEAD)" ]] ||
    fail "Rebuild the DMG from this commit before publishing."
[[ $(cat VERSION) == "$version" && $(cat "$stage/version") == "$version" ]] ||
    fail "The source and verified DMG must match VERSION."
checksum=$(shasum -a 256 "$image")
[[ $checksum == "$(cat "$stage/SHA256SUMS")" ]] || fail "The verified DMG has changed."
tag=$(git tag --list "v$version")
[[ -z $tag ]] || fail "This version already has a tag."
[[ -s docs/index.html && -s docs/guide.html ]] || fail "Missing website or setup guide."
[[ $(awk '$1 == "###" {print $2; exit}' CHANGES.md) == "$version" ]] ||
    fail "The first changelog entry must match VERSION."
if grep -Eiq '([0-9]+\.[0-9]+ beta|received for the beta|beta defaults)' docs/{index,guide}.html; then
    fail "Update the private beta instructions before publishing the public guide."
elif [[ $? != 1 ]]; then
    fail "Unable to check the public guide."
fi
