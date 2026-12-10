#!/bin/bash
# Adapted from xPROMSx/3x-ui-auto-nginx and xPROMSx/Xray-Auto-Lite.
# See docs/implementation-notes.md.

readonly COMMAND=/usr/local/sbin/nginx-sites-manager
readonly STATE=/var/lib/nginx-sites-manager INITIALIZED=/var/lib/nginx-sites-manager/initialized
readonly RUN_DIR=/run/nginx-sites-manager WEB=/var/www/nginx-sites ACME=/var/www/acme
readonly AVAILABLE=/etc/nginx/sites-available ENABLED=/etc/nginx/sites-enabled
readonly LE=/etc/letsencrypt
UI_LANG=en

ui_text() {
    local format=$1
    [[ $UI_LANG != ru ]] || format=$2
    shift 2
    # Formats are literal UI text. User input is passed as arguments.
    # shellcheck disable=SC2059
    printf "$format" "$@"
}

checked() {
    local status
    "$@" && return 0
    status=$?
    ui_text '%s failed (exit %s).\n' 'Ошибка команды %s (код %s).\n' "$1" "$status" >&2
    return "$status"
}

select_language() {
    local answer
    while true; do
        printf '1. Русский\n2. English\nSelect / Выбор: '
        IFS= read -r answer || return 1
        case $answer in
            1) UI_LANG=ru; return 0 ;;
            2) UI_LANG=en; return 0 ;;
            *) printf 'Invalid selection / Неверный выбор.\n' ;;
        esac
    done
}

with_lock() (
    checked install -d -m 0700 "$RUN_DIR" || return 1
    umask 022
    exec 9>"$RUN_DIR/operation.lock" || return 1
    if ! flock -n 9; then
        ui_text 'Another operation is running.\n' 'Выполняется другая операция.\n' >&2
        return 75
    fi
    # Keep the descriptor in this subshell alone, even if a command starts a daemon.
    "$@" 9>&-
)

valid_hostname() {
    local LC_ALL=C label
    local -a labels
    (( ${#1} <= 253 )) &&
        [[ $1 =~ ^[a-zA-Z0-9.-]+$ && $1 == *.* && $1 != *. && ! ${1##*.} =~ ^[0-9]+$ ]] || return 1
    IFS=. read -r -a labels <<< "$1"
    for label in "${labels[@]}"; do
        [[ $label =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] || return 1
    done
}

normalize_domain() {
    local LC_ALL=C
    valid_hostname "$1" && printf '%s\n' "${1,,}"
}

valid_count() { [[ $1 =~ ^([1-9]|10)$ ]]; }

certificate_name() {
    local digest
    digest=$(printf '%s' "$1" | sha256sum) || return 1
    printf 'nsm-%s\n' "${digest%% *}"
}

atomic_write() {
    local target=$1 mode=$2 temporary
    temporary=$(mktemp "${target%/*}/.nsm.XXXXXX") || return 1
    if checked cat > "$temporary" && checked chmod "$mode" "$temporary" &&
        checked mv -fT -- "$temporary" "$target"; then
        return 0
    fi
    checked rm -f -- "$temporary"
    return 1
}

install_command() {
    local source
    source=$(realpath -e -- "${BASH_SOURCE[0]}") || return 1
    [[ $source == "$COMMAND" ]] || checked atomic_write "$COMMAND" 0755 < "$source"
}

apply_nginx() {
    checked nginx -t && checked systemctl reload nginx.service
}

prepare() {
    [[ ! -f $INITIALIZED ]] || return 0
    checked apt-get update </dev/null &&
        DEBIAN_FRONTEND=noninteractive checked apt-get -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold install -y             --no-install-recommends nginx certbot ca-certificates curl openssl util-linux </dev/null || return 1
    checked rm -rf -- /etc/nginx/conf.d "$AVAILABLE" "$ENABLED" /var/www/html "$WEB" "$ACME" &&
        checked install -d -m 0755 /etc/nginx/conf.d "$AVAILABLE" "$ENABLED" "$WEB"           "$ACME" "$ACME/.well-known" "$ACME/.well-known/acme-challenge" "$LE/renewal-hooks/deploy" "$STATE" || return 1
    checked atomic_write /etc/nginx/nginx.conf 0644 <<'NGINX' || return 1
user www-data;
worker_processes auto;
pid /run/nginx.pid;
error_log /var/log/nginx/error.log;

events { worker_connections 768; }
http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    access_log /var/log/nginx/access.log;
    sendfile on;
    ssl_protocols TLSv1.2 TLSv1.3;
    server_names_hash_bucket_size 512;
    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}
NGINX
    checked atomic_write /etc/nginx/conf.d/nginx-sites-manager-default.conf 0644 <<'NGINX' || return 1
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    return 404;
}
server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
}
NGINX
    local hook=$LE/renewal-hooks/deploy/nginx-sites-manager
    checked atomic_write "$hook" 0755 <<'HOOK' || return 1
#!/bin/sh
/usr/sbin/nginx -t || exit $?
/usr/bin/systemctl reload nginx.service
HOOK
    checked sh -n "$hook" && checked nginx -t &&
        checked systemctl enable --now nginx.service certbot.timer &&
        checked systemctl reload nginx.service && checked atomic_write "$INITIALIZED" 0644 </dev/null
}

render_site() {
    local domain=$1 cert_name=${2:-} root=$WEB/$1/public_html
    cat <<NGINX || return 1
server {
    listen 80;
    listen [::]:80;
    server_name $domain;
    root $root;
    index index.html;
    location ^~ /.well-known/acme-challenge/ {
        root $ACME;
        default_type text/plain;
        try_files \$uri =404;
    }
NGINX
    if [[ -z $cert_name ]]; then
        cat <<'NGINX'
    location / { try_files $uri $uri/ =404; }
}
NGINX
        return
    fi
    cat <<NGINX
    location / { return 301 https://$domain\$request_uri; }
}
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $domain;
    root $root;
    index index.html;
    ssl_certificate $LE/live/$cert_name/fullchain.pem;
    ssl_certificate_key $LE/live/$cert_name/privkey.pem;
    location / { try_files \$uri \$uri/ =404; }
}
NGINX
}

site_domains() {
    local LC_ALL=C path domain
    for path in "$AVAILABLE"/*; do
        domain=${path##*/}
        if [[ -f $path && ! -L $path && $domain == "${domain,,}" ]] && valid_hostname "$domain"; then
            printf '%s\n' "$domain"
        fi
    done
}

site_state() {
    if [[ ! -L $ENABLED/$1 ]]; then
        printf 'disabled\n'
    elif grep -q '^    ssl_certificate ' "$AVAILABLE/$1"; then
        printf 'https\n'
    else
        printf 'http\n'
    fi
}

write_site() {
    (
        set -o pipefail
        render_site "$@" | atomic_write "$AVAILABLE/$1" 0644
    )
}

# Return 0 for HTTPS, 10 for HTTP, 11 for a site that could not be created,
# and 12 for an Nginx application error that should stop an initial batch.
add_site() {
    local domain cert_name state root status backup
    local -a domains args
    domain=$(normalize_domain "$1") || return 11
    root=$WEB/$domain/public_html
    printf '\n%s — %s\n' "$domain" "$root"
    if [[ -f $AVAILABLE/$domain ]]; then
        state=$(site_state "$domain")
        case $state in
            https) ui_text 'Site already added.\n' 'Сайт уже добавлен.\n'; return 0 ;;
            disabled) ui_text 'Finish removing this site using option 3.\n' 'Завершите удаление сайта через пункт 3.\n'; return 11 ;;
        esac
    else
        mapfile -t domains < <(site_domains)
        if (( ${#domains[@]} >= 10 )); then
            ui_text 'Limit reached (10 sites).\n' 'Достигнут лимит в 10 сайтов.\n'
            return 11
        fi
        checked install -d -m 0755 "$WEB/$domain" "$root" || return 11
        if [[ ! -e $root/index.html ]]; then
            checked atomic_write "$root/index.html" 0644 <<HTML || return 11
<!doctype html>
<html lang="en"><meta charset="utf-8"><title>$domain</title><h1>$domain</h1></html>
HTML
        fi
        if ! checked write_site "$domain" ||
            ! checked ln -s -- "$AVAILABLE/$domain" "$ENABLED/$domain" ||
            ! apply_nginx; then
            checked rm -f -- "$ENABLED/$domain" "$AVAILABLE/$domain"
            return 12
        fi
    fi

    cert_name=$(certificate_name "$domain") || return 10
    args=(certonly --webroot --webroot-path "$ACME" --cert-name "$cert_name" -d "$domain"
          --keep-until-expiring --non-interactive --agree-tos --register-unsafely-without-email)
    if certbot "${args[@]}" </dev/null; then
        backup=$(mktemp "$AVAILABLE/.nsm.XXXXXX") || return 13
        if ! checked cp -p -- "$AVAILABLE/$domain" "$backup"; then
            checked rm -f -- "$backup"
            return 13
        fi
        if checked write_site "$domain" "$cert_name" && apply_nginx; then
            checked rm -f -- "$backup"
            ui_text 'HTTPS enabled.\n' 'HTTPS включён.\n'
            return 0
        fi
        checked mv -fT -- "$backup" "$AVAILABLE/$domain" || return 12
        ui_text 'HTTP retained. HTTPS configuration failed.\n' 'HTTP сохранён. Не удалось применить HTTPS.\n'
        return 13
    else
        status=$?
        ui_text 'HTTP, certificate not obtained (certbot exit %s). Check DNS, port 80 and /var/log/letsencrypt/letsencrypt.log.\n' \
            'HTTP, сертификат не получен (код certbot %s). Проверьте DNS, порт 80 и /var/log/letsencrypt/letsencrypt.log.\n' "$status" >&2
        return 10
    fi
}

remove_site() {
    local domain=$1 revision=$2 cert_name status
    if [[ $revision != "$(stat -c '%i:%y' -- "$AVAILABLE/$domain" 2>/dev/null)" ]]; then
        ui_text 'The site changed. Select it again.\n' 'Сайт изменился. Выберите его снова.\n' >&2
        return 1
    fi
    if [[ -L $ENABLED/$domain ]]; then
        checked rm -- "$ENABLED/$domain" || return 1
        if ! apply_nginx; then
            checked ln -s -- "$AVAILABLE/$domain" "$ENABLED/$domain"
            return 1
        fi
    else
        # A previous operation may have been interrupted before reload.
        apply_nginx || return 1
    fi
    cert_name=$(certificate_name "$domain") || return 1
    if [[ -e $LE/renewal/$cert_name.conf || -d $LE/live/$cert_name || -d $LE/archive/$cert_name ]]; then
        if certbot delete --cert-name "$cert_name" --non-interactive </dev/null; then
            :
        else
            status=$?
            ui_text '%s is disabled. Certbot delete failed (exit %s). See /var/log/letsencrypt/letsencrypt.log.\n' \
                '%s отключён. Ошибка certbot delete (код %s). См. /var/log/letsencrypt/letsencrypt.log.\n' "$domain" "$status" >&2
            return 1
        fi
    fi
    checked rm -rf -- "$WEB/$domain" && checked rm -- "$AVAILABLE/$domain" || return 1
    ui_text 'Removed %s.\n' 'Удалён %s.\n' "$domain"
}

list_sites() {
    local domain state url label index=0
    if (( $# == 0 )); then
        ui_text 'No sites.\n' 'Сайтов нет.\n'
    fi
    for domain in "$@"; do
        state=$(site_state "$domain")
        case $state in
            https) url=https://$domain; label=$(ui_text 'HTTPS enabled' 'HTTPS включён') ;;
            http) url=http://$domain; label=HTTP ;;
            disabled) url=http://$domain; label=$(ui_text 'disabled, removal incomplete' 'отключён, удаление не завершено') ;;
        esac
        printf '%s. %s | %s | %s | %s\n' "$((++index))" "$domain" "$label" "$url" "$WEB/$domain/public_html"
    done
}

delete_menu() {
    local answer domain revision
    local -a domains
    mapfile -t domains < <(site_domains)
    list_sites "${domains[@]}"
    (( ${#domains[@]} > 0 )) || return 0
    while true; do
        ui_text 'Site number (0 cancels): ' 'Номер сайта (0 — отмена): '
        IFS= read -r answer || return 1
        [[ $answer != 0 ]] || return 0
        if valid_count "$answer" && (( answer <= ${#domains[@]} )); then break; fi
        ui_text 'Invalid selection.\n' 'Неверный выбор.\n'
    done
    domain=${domains[answer-1]}
    revision=$(stat -c '%i:%y' -- "$AVAILABLE/$domain") || return 0
    ui_text 'Delete %s, its certificate and all files in %s? [y/N] ' \
        'Удалить %s, его сертификат и все файлы в %s? [д/Н] ' "$domain" "$WEB/$domain"
    IFS= read -r answer || return 1
    case $answer in
        y|Y|д|Д) with_lock remove_site "$domain" "$revision" || : ;;
    esac
}

read_domain() {
    local answer previous
    while true; do
        ui_text 'Domain: ' 'Домен: ' >&2
        IFS= read -r answer || return 1
        if ! answer=$(normalize_domain "$answer"); then
            ui_text 'Invalid domain.\n' 'Недопустимый домен.\n' >&2
            continue
        fi
        for previous in "$@"; do
            if [[ $previous == "$answer" ]]; then
                ui_text 'Domain already entered.\n' 'Домен уже введён.\n' >&2
                continue 2
            fi
        done
        printf '%s\n' "$answer"
        return 0
    done
}

initial_batch() {
    prepare || return 1
    local domain result stopped=0
    local -a https=() http=() failed=()
    for domain in "$@"; do
        result=11
        if (( ! stopped )); then
            result=0
            add_site "$domain" || result=$?
        fi
        case $result in
            0) https+=("$domain") ;;
            10) http+=("$domain") ;;
            13) http+=("$domain"); stopped=1 ;;
            *) failed+=("$domain"); (( result != 12 )) || stopped=1 ;;
        esac
    done
    ui_text '\nHTTPS: %s\nHTTP: %s\nNot created: %s\n' \
        '\nHTTPS: %s\nHTTP: %s\nНе созданы: %s\n' "${https[*]:--}" "${http[*]:--}" "${failed[*]:--}"
}

show_status() {
    local -a domains
    mapfile -t domains < <(site_domains)
    ui_text 'Sites: %s/10\n' 'Сайтов: %s/10\n' "${#domains[@]}"
    checked nginx -t
    printf 'nginx.service: '; systemctl is-active nginx.service
    printf 'certbot.timer: '; systemctl is-active certbot.timer
    systemctl list-timers --no-pager certbot.timer
}

menu() {
    local answer domain
    local -a domains
    while true; do
        printf '\nNGINX Sites Manager\n\n'
        ui_text '1. List sites\n2. Add site\n3. Remove site\n4. Status\n0. Exit\nSelect an option: ' \
            '1. Список сайтов\n2. Добавить сайт\n3. Удалить сайт\n4. Статус\n0. Выход\nВыберите пункт: '
        IFS= read -r answer || return 0
        case $answer in
            0) return 0 ;;
            1) mapfile -t domains < <(site_domains); list_sites "${domains[@]}" ;;
            2) domain=$(read_domain) || return 0; with_lock add_site "$domain" ;;
            3) delete_menu || return 0 ;;
            4) show_status ;;
            *) ui_text 'Invalid selection.\n' 'Неверный выбор.\n' ;;
        esac
    done
}

main() {
    local count domain
    local -a domains=()
    if (( EUID != 0 )); then
        printf 'Run with sudo / Запустите через sudo: sudo bash %q\n' "$0" >&2
        return 1
    fi
    select_language || return 0
    if [[ ! -f $INITIALIZED ]]; then
        ui_text 'For clean Ubuntu 24.04. This replaces the web configuration.\n' \
            'Для чистой Ubuntu 24.04. Веб-конфигурация будет заменена.\n'
        while true; do
            ui_text 'How many sites (1 to 10)? ' 'Сколько сайтов создать? От 1 до 10: '
            IFS= read -r count || return 0
            valid_count "$count" && break
        done
        while (( ${#domains[@]} < count )); do
            domain=$(read_domain "${domains[@]}") || return 0
            domains+=("$domain")
        done
    fi
    with_lock install_command || return 1
    if (( ${#domains[@]} )); then
        with_lock initial_batch "${domains[@]}" || return 1
    fi
    menu
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
