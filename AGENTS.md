# NGINX Sites Manager

Keep the product in one Bash executable for a clean Ubuntu 24.04 VM or VPS with systemd. Use Ubuntu packages and keep domain records in Nginx sites-available. Keep user files on HTTPS retry or failed certificate deletion. Product paths and source provenance are in docs/implementation-notes.md.

Check changes with `bash -n nginx-sites-manager.sh`, `shellcheck nginx-sites-manager.sh` and `git diff --check`. Run the installer only in a disposable VM during development. Update the PR with the exact checked SHA and results.

Use local Git identity xPROMSx <102687702+xPROMSx@users.noreply.github.com> for author and committer. Branch from main, open one Draft PR and report exact tested SHA and check outcomes. Owner approval is required for merge, releases and operations on a real VPS.
