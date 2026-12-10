# NGINX Sites Manager

[Русский](README.md)

A terminal menu for 1–10 static sites on one Ubuntu 24.04 server. Each entered domain has its own directory, Nginx configuration and certificate. Add `www.example.com` separately if you want to serve it.

## Installation

Use a clean Ubuntu 24.04 server with systemd and `sudo` access. First-time setup replaces the web configuration and clears the default `/var/www/html` directory. Point your domains to the server and allow inbound TCP on ports 80 and 443. Any published AAAA record must point to the same server over working IPv6. Configure DNS and network rules with your provider.

Run over SSH. The command using `main` is for use after the first PR is merged.

```bash
installer=$(mktemp)
curl -fsSL https://raw.githubusercontent.com/xPROMSx/nginx-sites-manager/main/nginx-sites-manager.sh -o "$installer" &&
    sudo bash "$installer"
rm -f "$installer"
```

Select Russian or English, choose how many sites to add, and enter domain names such as `example.com`. Certbot requests Let's Encrypt certificates and automatically accepts the CA's terms.

## Manage sites

Open the menu with `sudo nginx-sites-manager`. Upload your files to `/var/www/nginx-sites/<domain>/public_html` and replace `index.html`. **List sites** shows the address, status and directory. Enter an existing HTTP domain under **Add site** to retry issuance while keeping the uploaded files. **Remove site** deletes the selected site's certificate and all its files after confirmation.

Certbot automatically renews certificates through `certbot.timer`. **Status** shows the local service state. See `/var/log/letsencrypt/letsencrypt.log` for issuance or renewal failures.

## Checks

Installation and the site lifecycle were verified in a disposable Ubuntu 24.04 VM with the Pebble ACME server. The run covered ten sites, retrying issuance and removal after failures, a changed TLS serial after renewal, and a cold boot. Draft PR #1 records the run. [Verification results](https://github.com/xPROMSx/nginx-sites-manager/pull/1)
