# NGINX Sites Manager

[Русский](README.md)

A terminal menu for 1–10 static sites on one Ubuntu 24.04 server. Each entered domain has its own directory, Nginx configuration and certificate. Add `www.example.com` separately if you want to serve it.

## Installation

Use a clean VPS with Ubuntu 24.04, systemd and `sudo` access. First-time setup prepares the entire web server for management by NGINX Sites Manager. Existing sites and files in the directories listed below will be deleted.

The installer replaces `/etc/nginx/nginx.conf` and clears these directories:

- `/etc/nginx/conf.d/`
- `/etc/nginx/sites-available/`
- `/etc/nginx/sites-enabled/`
- `/var/www/html/`
- `/var/www/nginx-sites/`
- `/var/www/acme/`

The manager creates a Certbot deploy hook at `/etc/letsencrypt/renewal-hooks/deploy/nginx-sites-manager`.

Before running the installer, point your domains to the server and allow inbound TCP on ports 80 and 443. Any published AAAA record must point to the same server over working IPv6 with Nginx reachable. Configure DNS and network rules with your provider.

The download requires `curl`. If it is missing, run `sudo apt update && sudo apt install curl` on the server.

Run over SSH. The command using `main` is for use after the first PR is merged.

```bash
(
    installer=$(mktemp) || exit $?
    trap 'rm -f -- "$installer" || :' EXIT
    curl -fsSL https://raw.githubusercontent.com/xPROMSx/nginx-sites-manager/main/nginx-sites-manager.sh -o "$installer" &&
        sudo bash "$installer"
)
```

Select Russian or English, choose how many sites to add, and enter domain names such as `example.com`. Certbot requests Let's Encrypt certificates and automatically accepts the CA's terms.

## Manage sites

Open the menu with `sudo nginx-sites-manager`. **List sites** shows the address, status and directory. Enter an existing HTTP domain under **Add site** to retry issuance while keeping the uploaded files. **Remove site** deletes the selected site's certificate and all its files after confirmation.

### Upload files

The site directory is `/var/www/nginx-sites/<domain>/public_html/`. It belongs to root. Over SFTP or with WinSCP, upload the contents of your site folder, including `index.html`, to a folder named `site-upload` in your home directory on the server. The file should be at `~/site-upload/index.html`.

Then sign in over SSH with the same account and copy the contents using `sudo`. Replace `example.com` in the example with the domain you added in the manager. The command copies the files directly into `public_html/` and replaces any existing files with the same names, including `index.html`.

```bash
sudo cp -R -- "$HOME/site-upload/." /var/www/nginx-sites/example.com/public_html/
```

### Certificates

Let's Encrypt certificates renew automatically through `certbot.timer`. Expiration reminder emails are not configured. If issuance or renewal fails, check `/var/log/letsencrypt/letsencrypt.log`. **Status** shows the local service state.

## Checks

Installation and the site lifecycle were verified in a disposable Ubuntu 24.04 VM with the Pebble ACME server. The run covered ten sites, retrying issuance and removal after failures, a changed TLS serial after renewal, and a cold boot. Draft PR #1 records the run. [Verification results](https://github.com/xPROMSx/nginx-sites-manager/pull/1)
