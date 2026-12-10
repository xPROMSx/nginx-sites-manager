# NGINX Sites Manager

Keep the product in one Bash executable for a clean Ubuntu 24.04 VM or VPS with systemd. Use Ubuntu packages and keep domain records in Nginx sites-available. Keep user files on HTTPS retry or failed certificate deletion. Product paths and test provenance are in docs/implementation-notes.md.

Run `bash tests/static.sh` during development. For integration, commit the candidate and run `bash tests/fresh/run-local.sh` on Linux with Docker, xui-systemd-tools:latest and KVM. The installer runs only in the disposable VM. GitHub Actions uses the same acceptance and tests the PR head. Use Pebble for integration. Keep test keys, virtual disks and credentials outside Git and artifacts.

Use local Git identity xPROMSx <102687702+xPROMSx@users.noreply.github.com> for author and committer. Branch from main, open one Draft PR and report exact tested SHA and check outcomes. Owner approval is required for merge, releases and operations on a real VPS.
