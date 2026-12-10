# Implementation notes

| Donor revision | Adaptation |
| --- | --- |
| `3x-ui-auto-nginx@958efa4f6e160b0ccb22ba36eb5229ebfb6e4e96` | Bash hostname validation, ACME webroot, Certbot issuance/deletion, Nginx validation and reload, certificate timer. |
| `Xray-Auto-Lite@5c17b1bdad0f21cde99d31593d0d6664406060dd` | Menu and operation lock, numeric last-label rejection, SHA-256 lineage naming, Certbot reuse and deploy hook. |

The product depends on Bash and standard Ubuntu packages. Noninteractive APT preserves the Certbot conffile during package installation. Its initial preparation owns `/etc/nginx/nginx.conf`, the three Nginx include directories, `/var/www/html`, `/var/www/nginx-sites` and `/var/www/acme`. The marker at `/var/lib/nginx-sites-manager/initialized` is written before adding sites. The enabled symlink and TLS directive determine the state of each record in `sites-available`. Operation locks cover writes and release between menu actions.

Site changes validate the complete Nginx configuration before reload. If initial HTTP application fails, the new configuration and link are removed. If HTTPS application fails, the previous HTTP configuration is restored. Removal keeps the available file and user files until Certbot deletion succeeds. Certbot owns its own lock and renewal state.
