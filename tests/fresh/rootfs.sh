#!/bin/bash
# Rootfs preparation adapted from Xray-Auto-Lite tests/fresh/run-local.sh.
set -Eeuo pipefail
rootfs=$1
[[ -s $rootfs ]] && exit 0
mkdir -p "$(dirname "$rootfs")"
exec 8>"$rootfs.lock"
flock 8
[[ -s $rootfs ]] && exit 0
tmp=$(mktemp "$rootfs.XXXXXX")
image="nginx-sites-manager-rootfs:$(basename "$tmp" | tr '[:upper:]' '[:lower:]')"
cid=
cleanup() {
    if [[ -n $cid ]]; then docker rm "$cid" >/dev/null; fi
    docker image rm "$image" >/dev/null 2>&1 || :
    rm -f -- "$tmp"
}
trap cleanup EXIT
docker build --pull=false --build-arg DISTRO=ubuntu:24.04 -t "$image" -f tests/fresh/rootfs.Dockerfile .
cid=$(docker create "$image")
docker export "$cid" -o "$tmp"
chmod 0444 "$tmp"
mv -f "$tmp" "$rootfs"
