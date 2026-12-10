#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts=(nginx-sites-manager.sh tests/static.sh tests/fresh/*.sh)
for script in "${scripts[@]}"; do bash -n "$script"; done
shellcheck "${scripts[@]}"
git diff --check
if [[ -n ${1:-} ]]; then git diff --check "$1...HEAD"; fi
python3 - <<'PY'
from pathlib import Path
for path in Path('tests/fresh').glob('*.py'):
    compile(path.read_bytes(), str(path), 'exec')
PY
# shellcheck source=nginx-sites-manager.sh
source ./nginx-sites-manager.sh
[[ $(normalize_domain 'ExAmPle.COM') == example.com ]]
[[ $(normalize_domain 'abc.xn--p1ai') == abc.xn--p1ai ]]
for name in 'https://example.com' 'example.com:80' 'example.com/a' '*.example.com' \
    'example .com' '127.0.0.1' 'example.123' 'host' '-a.example' 'a-.example' \
    'a..example' 'example.com.' '.example.com' 'тест.example' 'a;id.example'; do
    if valid_hostname "$name"; then printf 'Unexpected valid domain: %q\n' "$name" >&2; exit 1; fi
done
printf -v label '%063d' 0
printf -v last 'a%060d' 0
valid_hostname "$label.$label.$label.$last"
if valid_hostname "$label.$label.$label.${last}b" || valid_hostname "${label}a.example"; then
    echo 'Accepted a name that exceeds an ASCII length limit.' >&2
    exit 1
fi
valid_count 1
valid_count 10
if valid_count 0 || valid_count 11 || valid_count 01; then exit 1; fi
[[ $(certificate_name example.com) == nsm-a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce1947 ]]
printf 'PASS Static\n'
