#!/bin/sh
# Build one image (P0-IMAGE-LAYOUT, #12): images/build.sh [extra packer args]
# Fixes the image version once, before Packer starts. Packer re-evaluates timestamp() during a
# build, so a version computed inside the template can differ between the output folder and
# the files in it.
set -eu
cd "$(dirname "$0")"
version="${IMAGE_VERSION:-debian13-$(date -u +%Y-%m-%d-%H%M)}"
case "$version" in *[!a-z0-9.-]*) echo "bad image version: $version" >&2; exit 2 ;; esac
[ -e "output/$version" ] && { echo "output/$version already exists; images are immutable, pick a new version" >&2; exit 1; }
echo "building $version"
packer init . >/dev/null
packer build -var-file=local.pkrvars.hcl -var "image_version=$version" "$@" .
echo "image: $(pwd)/output/$version/$version.ova"
