#!/bin/bash
# Adapted from Xray-Auto-Lite tests/fresh/run.sh.
# Copyright (C) 2026 xPROMSx contributors
# SPDX-License-Identifier: GPL-3.0-only
set -Eeuo pipefail
export LC_ALL=C
sha=${NSM_SHA:-$(git rev-parse HEAD)}
artifacts=${NSM_ARTIFACTS:-$PWD/.artifacts/fresh}
mkdir -p "$artifacts"
printf 'SHA %s\n' "$sha" > "$artifacts/report.txt"
exec > >(tee "$artifacts/runner.log") 2>&1
work=
pebble_pid='' dns_pid=''
if (( EUID == 0 )); then sudo() { "$@"; }; fi
cleanup() {
    local status=$? log pid
    trap - EXIT
    for pid in "$pebble_pid" "$dns_pid"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
    done
    if [[ -n $work ]]; then
        for log in "$work/"*.log; do
            [[ ! -f $log ]] || cp -- "$log" "$artifacts/"
        done
        sudo rm -rf -- "$work"
    fi
    if (( status == 0 )); then
        printf 'PASS Fresh Ubuntu 24.04\n'
    else
        printf 'FAIL Fresh Ubuntu 24.04 (exit %s)\n' "$status"
    fi | tee -a "$artifacts/report.txt"
    if [[ -n ${NSM_ARTIFACT_OWNER:-} ]]; then
        chown "$NSM_ARTIFACT_OWNER" "$artifacts/"*.log "$artifacts/report.txt"
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'echo "Fresh failed at run.sh:$LINENO (exit $?)" >&2' ERR
python3 tests/fresh/kvm.py
work_root=${NSM_WORKDIR_ROOT:-${TMPDIR:-/tmp}}
mkdir -p "$work_root"
work=$(mktemp -d "$work_root/nsm-fresh.XXXXXX")
rootfs=${NSM_ROOTFS_CACHE:-"$work/rootfs.tar"}
if [[ ! -s $rootfs ]]; then bash tests/fresh/rootfs.sh "$rootfs"; fi
mkdir "$work/root"
sudo tar -xf "$rootfs" -C "$work/root"
phase_started=$SECONDS
kernel=$(find /boot -maxdepth 1 -name 'vmlinuz-*-generic' -type f | sort -V | tail -1)
version=${kernel##*/vmlinuz-}
test -n "$version"
if [[ -n ${NSM_KERNEL_CACHE:-} ]]; then
kernel_inputs=$( {
    sha256sum "$kernel"
    find "/lib/modules/$version" /etc/initramfs-tools -type f -printf '%p %s %T@\n' | sort
} | sha256sum | cut -d' ' -f1)
tools_id=${NSM_TOOLS_IMAGE_ID:-unknown}
cache=$NSM_KERNEL_CACHE
kernel_key=$(printf '%s\n%s\n%s\n' "$tools_id" "$version" "$kernel_inputs" | sha256sum | cut -c1-24)
mkdir -p "$cache"
kernel_cache="$cache/$kernel_key"
exec 8>"$cache/$kernel_key.lock"
flock 8
if [[ -s $kernel_cache/kernel && -s $kernel_cache/initrd ]]; then
    cp "$kernel_cache/kernel" "$work/kernel"
    cp "$kernel_cache/initrd" "$work/initrd"
    printf 'Kernel cache: HIT (%s)\n' "$kernel_key"
else
    cache_tmp=$(mktemp -d "$cache/$kernel_key.XXXXXX")
    mkinitramfs -o "$cache_tmp/initrd" "$version"
    cp "$kernel" "$cache_tmp/kernel"
    chmod 0444 "$cache_tmp/initrd" "$cache_tmp/kernel"
    if [[ -d $kernel_cache ]]; then rm -rf "$kernel_cache"; fi
    mv "$cache_tmp" "$kernel_cache"
    cp "$kernel_cache/kernel" "$work/kernel"
    cp "$kernel_cache/initrd" "$work/initrd"
    printf 'Kernel cache: MISS (%s)\n' "$kernel_key"
fi
exec 8>&-
chmod 0644 "$work/initrd" "$work/kernel"
else
    sudo mkinitramfs -o "$work/initrd" "$version"
    sudo cp "$kernel" "$work/kernel"
    sudo chmod 0644 "$work/initrd" "$work/kernel"
fi
printf 'Kernel preparation duration: %ss\n' "$((SECONDS - phase_started))"
ssh-keygen -q -t ed25519 -N '' -f "$work/ssh"
mkdir "$work/pebble"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$work/pebble/acme.key" \
    -out "$work/pebble/acme.crt" -subj /CN=10.0.2.2 -addext 'subjectAltName=IP:10.0.2.2' >/dev/null 2>&1
pebble_dir=$work/pebble
pebble_version=v2.10.1
pebble_sha=4f2fcb5bca8c85c9cf73ad140fccfc0d2be40bd81ab99879c79b7b8a0b4f70ed
if [[ -n ${NSM_FIXTURE_CACHE:-} && -s $NSM_FIXTURE_CACHE/pebble.tar.gz ]]; then
    cp "$NSM_FIXTURE_CACHE/pebble.tar.gz" "$pebble_dir/archive"
else
    curl -q -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
        "https://github.com/letsencrypt/pebble/releases/download/$pebble_version/pebble-linux-amd64.tar.gz" \
        -o "$pebble_dir/archive"
fi
printf '%s  %s\n' "$pebble_sha" "$pebble_dir/archive" | sha256sum --check
tar -xOf "$pebble_dir/archive" pebble-linux-amd64/linux/amd64/pebble > "$pebble_dir/pebble"
chmod 0700 "$pebble_dir/pebble"
cat > "$pebble_dir/pebble.json" <<PEBBLE
{"pebble":{"listenAddress":"0.0.0.0:14000","managementListenAddress":"127.0.0.1:15000",
"certificate":"$pebble_dir/acme.crt","privateKey":"$pebble_dir/acme.key","httpPort":18080,"tlsPort":18443,"retryAfter":{"authz":1,"order":1}}}
PEBBLE
python3 tests/fresh/fixtures.py > "$work/dns.log" 2>&1 &
dns_pid=$!
env -u PEBBLE_VA_ALWAYS_VALID PEBBLE_VA_NOSLEEP=1 PEBBLE_AUTHZREUSE=0 PEBBLE_WFE_NONCEREJECT=0 \
    "$pebble_dir/pebble" -config "$pebble_dir/pebble.json" -dnsserver 127.0.0.1:1053 \
    > "$work/pebble.log" 2>&1 &
pebble_pid=$!
for port in 14000 15000; do
    endpoint=dir
    output=/dev/null
    if [[ $port == 15000 ]]; then endpoint=roots/0; output=$work/issuer.crt; fi
    curl -fsS --noproxy '*' --cacert "$pebble_dir/acme.crt" --retry 10 --retry-connrefused --retry-max-time 20 \
        --connect-timeout 2 --max-time 5 --connect-to "10.0.2.2:$port:127.0.0.1:$port" "https://10.0.2.2:$port/$endpoint" -o "$output"
done
kill -0 "$dns_pid"
kill -0 "$pebble_pid"

sudo bash -s -- "$work" "$version" <<'ROOT'
set -euo pipefail
work=$1 version=$2
root=$work/root
rm -f "$root"/{.dockerenv,usr/sbin/policy-rc.d,etc/apt/apt.conf.d/docker-clean,etc/apt/apt.conf.d/docker-disable-periodic-update}
mkdir -p "$root"/{root/nsm,etc/systemd/network,etc/systemd/system/multi-user.target.wants,etc/letsencrypt,etc/ssh/sshd_config.d,usr/lib/modules,usr/local/share/ca-certificates}
cp -a "/lib/modules/$version" "$root/usr/lib/modules/"
cp nginx-sites-manager.sh tests/fresh/probe.py "$work/issuer.crt" "$root/root/nsm/"
cp "$work/pebble/acme.crt" "$root/usr/local/share/ca-certificates/nsm-acme.crt"
install -d -m 0700 "$root/root/.ssh"
install -m 0600 "$work/ssh.pub" "$root/root/.ssh/authorized_keys"
printf 'PermitRootLogin prohibit-password\nPort 2222\n' > "$root/etc/ssh/sshd_config.d/nsm.conf"
printf 'server = https://10.0.2.2:14000/dir\n' > "$root/etc/letsencrypt/cli.ini"
printf 'nsm-fresh\n' > "$root/etc/hostname"
printf '/dev/vda / ext4 defaults 0 1\n' > "$root/etc/fstab"
printf 'nameserver 10.0.2.3\n' > "$root/etc/nsm-resolv.conf"
ln -sf nsm-resolv.conf "$root/etc/resolv.conf"
printf '[Match]\nName=eth0\n[Network]\nDHCP=no\nAddress=10.0.2.15/24\nGateway=10.0.2.2\n' \
    > "$root/etc/systemd/network/10-nsm.network"
for unit in systemd-networkd ssh; do
    ln -sf "/usr/lib/systemd/system/$unit.service" "$root/etc/systemd/system/multi-user.target.wants/$unit.service"
done
ssh-keygen -A -f "$root" >/dev/null
truncate -s 8G "$work/disk.raw"
mkfs.ext4 -q -F -d "$root" "$work/disk.raw"
chmod 0644 "$work/disk.raw"
chown --reference="$work" "$work/disk.raw"
ROOT
python3 tests/fresh/acceptance.py "$work" | tee -a "$artifacts/report.txt"
