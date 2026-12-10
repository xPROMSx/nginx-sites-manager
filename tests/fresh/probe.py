"""Exercise the real menu, static serving and Certbot in the test guest."""
from contextlib import contextmanager
import fcntl
from hashlib import sha256
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import time

WEB = Path('/var/www/nginx-sites')
AVAILABLE = Path('/etc/nginx/sites-available')
ENABLED = Path('/etc/nginx/sites-enabled')
LE = Path('/etc/letsencrypt')
MARKER = Path('/var/lib/nginx-sites-manager/initialized')
ACME = Path('/var/www/acme/.well-known/acme-challenge/probe')
ISSUER = '/root/nsm/issuer.crt'
CLI = LE / 'cli.ini'
FIXTURE = 'server = https://10.0.2.2:14000/dir\n'
SITES = [f'site{i}.nsm.example' for i in range(1, 11)]
FIRST, SECOND, THIRD, FOURTH = SITES[:4]
EXTRA = 'extra.nsm.example'
UPLOAD = b'Uploaded static content\n'


def run(*args, data=None, check=True):
    result = subprocess.run(args, input=data, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=180)
    if check and result.returncode:
        raise RuntimeError(f'{args[0]} exited {result.returncode}\n{result.stdout.decode(errors="replace")}')
    return result


def menu(*lines, expect=None):
    data = '\n'.join(('2', *lines, '0', '')).encode()
    result = run('nginx-sites-manager', data=data)
    output = result.stdout.decode()
    if expect is not None and expect not in output:
        raise AssertionError(f'Missing {expect!r} in menu output:\n{output}')
    return output


def add(domain, expect='HTTPS enabled.'):
    menu('2', domain, expect=expect)


def index(domain):
    return WEB / domain / 'public_html/index.html'


def cert_name(domain):
    return 'nsm-' + sha256(domain.encode()).hexdigest()


def lineage(domain):
    return LE / 'live' / cert_name(domain)


def domains():
    return sorted(path.name for path in AVAILABLE.iterdir() if not path.name.startswith('.'))


def remove(domain, answer='y', expect=None):
    menu('3', str(domains().index(domain) + 1), answer, expect=expect)


# Adapted from Xray-Auto-Lite tests/fresh/probe.py TLS and curl probes.
def tls(domain):
    ctx = ssl.create_default_context(cafile=ISSUER)
    with socket.create_connection(('127.0.0.1', 443), timeout=10) as conn:
        with ctx.wrap_socket(conn, server_hostname=domain) as conn:
            return conn.getpeercert()['serialNumber']


def http(domain, path='/', *, https=False):
    port = 443 if https else 80
    proto = 'https' if https else 'http'
    return run('curl', '--noproxy', '*', '-sS', '--max-time', '10',
               '--resolve', f'{domain}:{port}:127.0.0.1', '--cacert', ISSUER,
               '-w', '\n%{http_code}\n%{redirect_url}', f'{proto}://{domain}{path}').stdout


def wait_for(check, message):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        try:
            result = check()
            if result:
                return result
        except (RuntimeError, OSError):
            pass
        time.sleep(.2)
    raise AssertionError(message)


def served(domain, body, *, https=True):
    wait_for(lambda: http(domain, https=https) == body + b'\n200\n',
             f'{domain} did not serve its own content')


def verify_https(domain):
    assert (AVAILABLE / domain).is_file()
    assert (ENABLED / domain).readlink() == AVAILABLE / domain
    assert (lineage(domain) / 'fullchain.pem').is_file()
    served(domain, index(domain).read_bytes())
    path = '/index.html?q=one%20two'
    # HTTP and HTTPS sockets can switch worker generations at different times.
    redirect = f'\n301\nhttps://{domain}{path}'.encode()
    wait_for(lambda: http(domain, path).endswith(redirect), f'{domain} did not redirect to HTTPS')
    assert http(domain, '/.well-known/acme-challenge/probe') == b'challenge\n200\n'
    return tls(domain)


def defaults(domain):
    wait_for(lambda: http(domain).endswith(b'\n404\n'), f'HTTP default did not reject {domain}')
    def rejects_sni():
        try:
            tls(domain)
        except ssl.SSLError as error:
            return error.reason == 'TLSV1_UNRECOGNIZED_NAME'
        return False

    wait_for(rejects_sni, f'Default HTTPS did not reject {domain}')


def services():
    for unit in ('nginx.service', 'certbot.timer'):
        assert run('systemctl', 'is-enabled', unit).stdout == b'enabled\n'
        assert run('systemctl', 'is-active', unit).stdout == b'active\n'
    run('nginx', '-t')


@contextmanager
def unavailable_acme():
    assert CLI.read_text() == FIXTURE
    CLI.write_text('server = https://10.0.2.2:14001/dir\n')
    try:
        yield
    finally:
        CLI.write_text(FIXTURE)


def lifecycle():
    print(run('nginx', '-v').stdout.decode().strip(), flush=True)
    print(run('certbot', '--version').stdout.decode().strip(), flush=True)
    print(run('dpkg-query', '-W', 'nginx', 'certbot').stdout.decode(), end='', flush=True)
    assert domains() == [FIRST, SECOND]
    assert MARKER.is_file()
    marker = MARKER.stat().st_mtime_ns
    ACME.write_bytes(b'challenge')
    first_serial, second_serial = (verify_https(domain) for domain in (FIRST, SECOND))
    assert first_serial != second_serial
    assert cert_name(FIRST) != cert_name(SECOND)
    assert index(FIRST).read_bytes() != index(SECOND).read_bytes()
    status = menu('1', '4', expect='Sites: 2/10')
    assert f'{FIRST} | HTTPS enabled | https://{FIRST}' in status
    assert 'nginx.service: active' in status and 'certbot.timer: active' in status
    print('PASS initial installation, separate TLS sites, HTTP redirect and ACME location')

    index(FIRST).write_bytes(UPLOAD)
    served(FIRST, UPLOAD)
    add(FIRST, 'Site already added.')
    assert tls(FIRST) == first_serial and MARKER.stat().st_mtime_ns == marker
    add(THIRD)
    verify_https(THIRD)
    served(FIRST, UPLOAD)
    assert verify_https(SECOND) == second_serial
    print('PASS user files, duplicate HTTPS and third site')

    # Keep one HTTP site at capacity to verify that the limit still permits its retry.
    with unavailable_acme():
        add(FOURTH, 'HTTP, certificate not obtained')
        assert not lineage(FOURTH).exists()
        index(FOURTH).write_bytes(UPLOAD)
        served(FOURTH, UPLOAD, https=False)
    for domain in SITES[4:]:
        add(domain)
        verify_https(domain)
    before = (LE / 'renewal').stat().st_mtime_ns
    add(EXTRA, 'Limit reached (10 sites).')
    assert domains() == sorted(SITES)
    assert not (WEB / EXTRA).exists() and not lineage(EXTRA).exists()
    assert (LE / 'renewal').stat().st_mtime_ns == before
    add(FOURTH)
    assert verify_https(FOURTH)
    served(FOURTH, UPLOAD)
    print('PASS real ACME outage, capacity and retry preserving HTTP-site files')

    remove(SECOND, answer='')
    assert verify_https(SECOND) == second_serial

    # Real Certbot returns an error while another process holds its config lock.
    with (LE / '.certbot.lock').open('a') as lock:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        remove(SECOND, expect='is disabled. Certbot delete failed')
    assert (AVAILABLE / SECOND).exists() and not (ENABLED / SECOND).exists()
    assert index(SECOND).exists() and lineage(SECOND).exists()
    assert 'disabled, removal incomplete' in menu('1')
    defaults(SECOND)
    add(SECOND, 'Finish removing this site using option 3.')
    remove(SECOND, expect=f'Removed {SECOND}.')
    assert not (AVAILABLE / SECOND).exists() and not (WEB / SECOND).exists()
    assert not lineage(SECOND).exists()
    add(EXTRA)
    verify_https(EXTRA)
    served(FIRST, UPLOAD)
    assert ACME.read_bytes() == b'challenge'
    print('PASS cancel, real Certbot delete failure, retry and slot reuse')

    # Leave a disabled record without a lineage, as after an interrupted deletion.
    (ENABLED / THIRD).unlink()
    run('nginx', '-t')
    run('systemctl', 'reload', 'nginx.service')
    run('certbot', 'delete', '--cert-name', cert_name(THIRD), '--non-interactive')
    remove(THIRD, expect=f'Removed {THIRD}.')
    assert not (WEB / THIRD).exists()
    print('PASS finishing deletion after lineage already removed')

    run('certbot', 'renew', '--cert-name', cert_name(FIRST), '--force-renewal',
        '--non-interactive', '--no-random-sleep-on-renew')
    def new_serial():
        serial = tls(FIRST)
        return serial if serial != first_serial else None
    renewed = wait_for(new_serial, 'Nginx did not load the renewed certificate')
    print(f'PASS renewal TLS serial {first_serial} -> {renewed}')
    services()
    Path('/root/nsm/reboot-state').write_text(f'{renewed}\n{marker}\n' + '\n'.join(domains()))
    print('PASS nginx.service and certbot.timer enabled and active')


def cold():
    renewed, marker, *expected = Path('/root/nsm/reboot-state').read_text().splitlines()
    assert domains() == expected
    assert MARKER.stat().st_mtime_ns == int(marker)
    services()
    for domain in expected:
        verify_https(domain)
    assert tls(FIRST) == renewed
    served(FIRST, UPLOAD)
    print('PASS cold boot, installed services, site files, certificates and marker')
    for domain in expected:
        remove(domain, expect=f'Removed {domain}.')
    assert domains() == []
    assert not list(WEB.iterdir())
    assert MARKER.stat().st_mtime_ns == int(marker)
    assert ACME.read_bytes() == b'challenge'
    defaults(FIRST)
    defaults('unknown.nsm.example')
    menu('1', expect='No sites.')
    add(FIRST)
    verify_https(FIRST)
    services()
    print('PASS zero sites, default servers, reopen menu and add again')


if __name__ == '__main__':
    {'lifecycle': lifecycle, 'cold': cold}[sys.argv[1]]()
