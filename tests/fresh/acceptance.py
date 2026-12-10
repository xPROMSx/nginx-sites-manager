"""Boot one disposable KVM disk and rerun probes after a cold boot."""
# Adapted from Xray-Auto-Lite tests/fresh/acceptance.py.
# Copyright (C) 2026 xPROMSx contributors
# SPDX-License-Identifier: GPL-3.0-only
import os
from pathlib import Path
import subprocess
import sys
import time

from kvm import preflight

WORK = Path(sys.argv[1])


def ssh_args(command, tty=False):
    return ['ssh', *(['-tt'] if tty else []),
            '-i', str(WORK / 'ssh'), '-o', 'BatchMode=yes',
            '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new',
            '-o', f'UserKnownHostsFile={WORK / "known_hosts"}',
            '-o', 'ConnectTimeout=3', '-p', '22220', 'root@127.0.0.1', command]


def ssh(command, *, timeout=25, data=None, tty=False):
    return subprocess.run(ssh_args(command, tty), input=data, capture_output=True, timeout=timeout)


def require(phase, command, *, timeout=90, data=None, tty=False):
    try:
        result = ssh(command, timeout=timeout, data=data, tty=tty)
    except subprocess.TimeoutExpired as exc:
        (WORK / f'{phase}.log').write_bytes((exc.stdout or b'') + (exc.stderr or b''))
        raise
    (WORK / f'{phase}.log').write_bytes(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f'{phase} failed (SSH exit {result.returncode}, see {phase}.log)')
    return result.stdout


def boot(phase):
    preflight()
    memory = os.environ.get('NSM_VM_RAM_MIB', '3072')
    cpus = os.environ.get('NSM_VM_CPUS', '2')
    with (WORK / f'{phase}-console.log').open('wb') as serial, \
         (WORK / f'{phase}-qemu.log').open('wb') as stderr:
        return subprocess.Popen([
            'qemu-system-x86_64', '-accel', 'kvm', '-cpu', 'host',
            '-m', memory, '-smp', cpus, '-nodefaults', '-no-reboot',
            '-display', 'none', '-serial', 'stdio', '-monitor', 'none',
            '-drive', f'file={WORK / "disk.raw"},format=raw,if=virtio',
            '-netdev', 'user,id=n0,hostfwd=tcp:127.0.0.1:22220-:2222,hostfwd=tcp:127.0.0.1:18080-:80',
            '-device', 'virtio-net-pci,netdev=n0',
            '-kernel', str(WORK / 'kernel'), '-initrd', str(WORK / 'initrd'),
            '-append', 'root=/dev/vda rw rootfstype=ext4 console=ttyS0 net.ifnames=0 noresume',
        ], stdin=subprocess.DEVNULL, stdout=serial, stderr=stderr)


def wait_ssh(vm, phase):
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        if vm.poll() is not None:
            raise RuntimeError(f'QEMU {phase} exited with code {vm.returncode}')
        if ssh('test "$(cat /proc/1/comm)" = systemd', timeout=8).returncode == 0:
            return
        time.sleep(1)
    raise RuntimeError(f'SSH did not become ready after {phase}')


def probe(phase):
    output = require(phase, f'python3 -u /root/nsm/probe.py {phase}', timeout=1000)
    print(output.decode(), end='', flush=True)


def main():
    vm = boot('first')
    try:
        wait_ssh(vm, 'first boot')
        require('trust-and-fixture',
                "update-ca-certificates && "
                "grep -Fx 'server = https://10.0.2.2:14000/dir' /etc/letsencrypt/cli.ini && "
                "curl --noproxy '*' -fsS --max-time 10 https://10.0.2.2:14000/dir && "
                "test ! -e /usr/sbin/nginx && test ! -e /usr/bin/certbot")
        installation = require('installation', 'bash /root/nsm/nginx-sites-manager.sh',
                               tty=True, timeout=480,
                               data=b'1\n2\nSite1.NSM.Example\nsite1.nsm.example\nsite2.nsm.example\n0\n')
        assert 'Домен уже введён.'.encode() in installation
        probe('lifecycle')
        ssh('systemctl poweroff')
        assert vm.wait(timeout=45) == 0
        vm = boot('cold')
        wait_ssh(vm, 'cold boot')
        probe('cold')
    except BaseException:
        if vm.poll() is None:
            try:
                require('guest-failure', 'journalctl -b -n 200 --no-pager; '
                        'tail -n 100 /var/log/nginx/error.log /var/log/letsencrypt/letsencrypt.log',
                        timeout=15)
            except (RuntimeError, subprocess.TimeoutExpired):
                pass
        raise
    finally:
        if vm.poll() is None:
            vm.terminate()
            try:
                vm.wait(timeout=15)
            except subprocess.TimeoutExpired:
                vm.kill()
                vm.wait()


if __name__ == '__main__':
    main()
