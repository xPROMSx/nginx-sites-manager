# Implementation notes

| Donor revision | Adaptation |
| --- | --- |
| `3x-ui-auto-nginx@958efa4f6e160b0ccb22ba36eb5229ebfb6e4e96` | Bash hostname validation, ACME webroot, Certbot issuance/deletion, Nginx validation and reload, certificate timer, KVM API and VM creation probe. |
| `Xray-Auto-Lite@5c17b1bdad0f21cde99d31593d0d6664406060dd` | Menu and operation lock, numeric last-label rejection, SHA-256 lineage naming, Certbot reuse and deploy hook. Fresh rootfs Dockerfile, archive/cache preparation, KVM and SSH boot, HTTP-01 DNS/Pebble fixtures, verified TLS serial checks and cold boot. |

The product depends on Bash and standard Ubuntu packages. Noninteractive APT preserves the Certbot conffile so the VM fixture keeps its local ACME endpoint during installation. Its initial preparation owns `/etc/nginx/nginx.conf`, the three Nginx include directories, `/var/www/html`, `/var/www/nginx-sites` and `/var/www/acme`. The marker at `/var/lib/nginx-sites-manager/initialized` is written before adding sites. The enabled symlink and TLS directive determine the state of each record in `sites-available`. Operation locks cover writes and release between menu actions.

Site changes validate the complete Nginx configuration before reload. If initial HTTP application fails, the new configuration and link are removed. If HTTPS application fails, the previous HTTP configuration is restored. Removal keeps the available file and user files until Certbot deletion succeeds. Certbot owns its own lock and renewal state.

Fresh uses the same scenario in CI and locally. Local runs reuse the donor's ext4 cache and tools image when available. The probe holds Certbot's config lock to induce a real failed deletion and temporarily disables the test ACME endpoint to verify HTTP recovery. Public installation and public ACME have separate acceptance.
