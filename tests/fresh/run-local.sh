#!/bin/bash
# Run the same Fresh acceptance as CI, from an immutable local commit.
set -Eeuo pipefail
workspace=$(git rev-parse --show-toplevel)
cd "$workspace"
[[ -z $(git status --porcelain) ]] || { echo 'Commit the exact candidate before Fresh.' >&2; exit 1; }
sha=$(git rev-parse HEAD)
artifacts=${NSM_ARTIFACTS:-$workspace/.artifacts/fresh}
mkdir -p "$artifacts"
artifacts=$(realpath "$artifacts")
printf 'SHA %s\n' "$sha" > "$artifacts/report.txt"
# Check KVM in the actual container before preparing images or caches.
image=xui-systemd-tools:latest
if ! docker run --rm --device=/dev/kvm -i "$image" python3 - < tests/fresh/kvm.py; then
    echo 'BLOCKED: Docker/KVM preflight failed.' | tee -a "$artifacts/report.txt" >&2
    exit 1
fi

cache=${NSM_LOCAL_CACHE:-$HOME/.cache/3x-ui-auto-nginx/lite-fresh}
fixtures=${NSM_FIXTURE_CACHE:-$HOME/.cache/3x-ui-auto-nginx/lite-tls-fixture}
mkdir -p "$cache/"{kernel,work} "$fixtures"
tools_id=$(docker image inspect "$image" --format '{{.Id}}')
distro=ubuntu:24.04
if ! docker image inspect "$distro" >/dev/null 2>&1; then docker pull "$distro"; fi
base_id=$(docker image inspect "$distro" --format '{{.Id}}')
dockerfile_sha=$(sha256sum tests/fresh/rootfs.Dockerfile | cut -d' ' -f1)
key=$(printf '%s\n%s\n%s\n%s\n' "$dockerfile_sha" "$base_id" "$distro" "$tools_id" | sha256sum | cut -c1-24)
rootfs=rootfs-ubuntu-24.04-$key.tar
bash tests/fresh/rootfs.sh "$cache/$rootfs"

source_dir=$(mktemp -d)
trap 'rm -rf -- "$source_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
git archive "$sha" | tar -x -C "$source_dir"
docker run --rm --device=/dev/kvm -w /workspace \
    -v "$source_dir:/workspace:ro" -v "$cache/$rootfs:/rootfs.tar:ro" \
    -v "$cache/kernel:/kernel-cache" -v "$cache/work:/vm-work" \
    -v "$fixtures:/fixtures:ro" -v "$artifacts:/artifacts" \
    -e "NSM_SHA=$sha" -e NSM_ROOTFS_CACHE=/rootfs.tar -e NSM_WORKDIR_ROOT=/vm-work \
    -e NSM_KERNEL_CACHE=/kernel-cache -e "NSM_TOOLS_IMAGE_ID=$tools_id" \
    -e NSM_FIXTURE_CACHE=/fixtures -e NSM_ARTIFACTS=/artifacts -e "NSM_ARTIFACT_OWNER=$(id -u):$(id -g)" \
    -e NSM_VM_CPUS=4 -e NSM_VM_RAM_MIB=6144 "$image" bash tests/fresh/run.sh
