#!/usr/bin/env bash
# AutoSSL — panel deployment targets

PANEL_NAME=""
PANEL_TARGET=""

PASARGUARDBOT_DIR="${PASARGUARDBOT_DIR:-/opt/pasarguardbot}"
PASARGUARDBOT_ENV="${PASARGUARDBOT_DIR}/.env"
PASARGUARDBOT_COMPOSE="${PASARGUARDBOT_DIR}/docker-compose.yml"
PASARGUARDBOT_MODE_FILE="${PASARGUARDBOT_DIR}/.install_mode"
PASARGUARDBOT_DEFAULT_PORT="6160"

# _panel_certs_root: certificate root folder for a known panel name
_panel_certs_root() {
    case "$1" in
        marzban)       echo "/var/lib/marzban/certs" ;;
        pasarguard)    echo "/var/lib/pasarguard/certs" ;;
        pasarguardbot) echo "/var/lib/pasarguardbot/certs" ;;
        pg-node)       echo "/var/lib/pg-node/certs" ;;
        *)             return 1 ;;
    esac
}

# normalize_panel_target: map a path that points at a known panel's data or
# certs folder to that panel and its per-domain folder.
# Sets PANEL_NAME and PANEL_TARGET. Example: "/var/lib/pasarguardbot/certs/"
# becomes panel "pasarguardbot" with "/var/lib/pasarguardbot/certs/<primary>".
normalize_panel_target() {
    local primary="$1" target="$2" panel="${3:-none}" name root base

    while [[ "$target" == */ && "$target" != "/" ]]; do target="${target%/}"; done
    PANEL_NAME="$panel"
    PANEL_TARGET="$target"

    for name in pasarguardbot pasarguard marzban pg-node; do
        root="$(_panel_certs_root "$name")"
        base="$(dirname "$root")"
        if [[ "$target" == "$root" || "$target" == "$base" ]]; then
            PANEL_NAME="$name"
            PANEL_TARGET="${root}/${primary}"
            log WARN "Path ${target} belongs to ${name} — using ${PANEL_TARGET} instead."
            return 0
        fi
        if [[ "$target" == "${root}/"* ]]; then
            PANEL_NAME="$name"
            return 0
        fi
    done
    return 0
}

# ── PasarguardBot helpers ─────────────────────────────────────────────────────

pasarguardbot_installed() {
    [[ -f "$PASARGUARDBOT_ENV" ]]
}

# pasarguardbot_env_get: print the active (uncommented) value of KEY from the bot's .env
pasarguardbot_env_get() {
    local key="$1" value
    pasarguardbot_installed || return 0
    value="$(grep -E "^[[:space:]]*${key}=" "$PASARGUARDBOT_ENV" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)"
    value="${value%$'\r'}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    value="${value#\"}"; value="${value%\"}"
    value="${value#\'}"; value="${value%\'}"
    printf '%s' "$value"
}

# _cert_has_domain: true when the certificate's CN/SAN lists the domain
_cert_has_domain() {
    local cert="$1" domain="$2"
    [[ -f "$cert" ]] || return 1
    openssl x509 -in "$cert" -noout -subject -ext subjectAltName 2>/dev/null \
        | grep -qiE "(DNS:|CN ?= ?)${domain//./\\.}([,[:space:]]|$)"
}

# pasarguardbot_cert_dir_for: print the folder the bot loads its certificate
# from when that certificate is for this domain (empty otherwise)
pasarguardbot_cert_dir_for() {
    local primary="$1" certfile dir
    certfile="$(pasarguardbot_env_get SSL_CERTFILE)"
    [[ -n "$certfile" ]] || return 0
    dir="$(dirname "$certfile")"
    if [[ "$(basename "$dir")" == "$primary" ]] || _cert_has_domain "$certfile" "$primary"; then
        printf '%s' "$dir"
    fi
    return 0
}

# _pasarguardbot_restart: restart only the bot, without tailing logs, so it
# also works from the renewal timer. Recreates the container when .env changed.
_pasarguardbot_restart() {
    local env_changed="${1:-0}" mode=""
    [[ -f "$PASARGUARDBOT_MODE_FILE" ]] && mode="$(tr -d '[:space:]' < "$PASARGUARDBOT_MODE_FILE")"

    if [[ "$mode" == "native" ]]; then
        if systemctl restart pasarguardbot.service </dev/null; then
            log INFO "PasarguardBot restarted."
        else
            log ERROR "PasarguardBot restart failed — run: pasarguardbot restart"
        fi
        return 0
    fi

    if ! command_exists docker; then
        log WARN "Docker not found — restart PasarguardBot manually to load the new certificate."
        return 0
    fi

    if [[ "$env_changed" -eq 1 && -f "$PASARGUARDBOT_COMPOSE" ]] && docker compose version &>/dev/null; then
        # the image tag comes from PASARGUARDBOT_IMAGE_TAG in .env, as in the bot's manager
        # env_file is read only when the container is created, so recreate it
        if docker compose --project-directory "$PASARGUARDBOT_DIR" -f "$PASARGUARDBOT_COMPOSE" \
            --env-file "$PASARGUARDBOT_ENV" up -d --no-deps --pull never --force-recreate bot </dev/null; then
            log INFO "PasarguardBot recreated with the new settings."
            return 0
        fi
        log WARN "Recreating PasarguardBot failed — trying a plain restart."
    fi

    if docker restart pasarguardbot >/dev/null 2>&1 </dev/null; then
        log INFO "PasarguardBot restarted."
        if [[ "$env_changed" -eq 1 ]]; then
            log WARN ".env changed but the container was not recreated — run 'pasarguardbot restart' once to apply it."
        fi
    else
        log ERROR "PasarguardBot restart failed — run: pasarguardbot restart"
    fi
    return 0
}

# _pasarguardbot_sync: point the bot's .env at the deployed certificate, fill
# WEBAPP_URL when it is still empty, then restart the bot
_pasarguardbot_sync() {
    local target="$1" primary="${2:-}" only_if_ours="${3:-0}"
    local cert="${target}/fullchain.pem" key="${target}/privkey.pem"
    local changed=0 port d primary_listed=0 current

    if ! pasarguardbot_installed; then
        log WARN "PasarguardBot not found at ${PASARGUARDBOT_DIR} — set SSL_CERTFILE/SSL_KEYFILE in its .env manually."
        return 0
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log DRY-RUN "Would point SSL_CERTFILE/SSL_KEYFILE in ${PASARGUARDBOT_ENV} at ${target} and restart the bot"
        return 0
    fi

    # On renewal, leave the bot alone if it is set up for a different domain.
    current="$(pasarguardbot_env_get SSL_CERTFILE)"
    if [[ "$only_if_ours" -eq 1 && -n "$current" && "$current" != "$cert" \
          && -z "$(pasarguardbot_cert_dir_for "$primary")" ]]; then
        log WARN "PasarguardBot uses another certificate (${current}) — not changing its .env."
        return 0
    fi

    if [[ "$current" != "$cert" ]]; then
        set_env_var "$PASARGUARDBOT_ENV" "SSL_CERTFILE" "$cert"
        changed=1
    fi
    if [[ "$(pasarguardbot_env_get SSL_KEYFILE)" != "$key" ]]; then
        set_env_var "$PASARGUARDBOT_ENV" "SSL_KEYFILE" "$key"
        changed=1
    fi
    [[ "$changed" -eq 1 ]] && log INFO "Set SSL_CERTFILE/SSL_KEYFILE in ${PASARGUARDBOT_ENV}."

    # WEBAPP_URL is only filled when empty, so a reverse-proxy URL is never overwritten.
    for d in "${DOMAINS[@]}"; do [[ "$d" == "$primary" ]] && primary_listed=1; done
    if [[ -n "$primary" && "$primary_listed" -eq 1 && -z "$(pasarguardbot_env_get WEBAPP_URL)" ]]; then
        port="$(pasarguardbot_env_get FASTAPI_PORT)"
        if grep -qE "^[[:space:]]*FASTAPI_PORT=" "$PASARGUARDBOT_ENV" && [[ -z "$port" ]]; then
            log WARN "FASTAPI_PORT is empty (web server off) — WEBAPP_URL left unset."
        else
            port="${port:-$PASARGUARDBOT_DEFAULT_PORT}"
            set_env_var "$PASARGUARDBOT_ENV" "WEBAPP_URL" "https://${primary}:${port}/api/webapp"
            log INFO "Set WEBAPP_URL=https://${primary}:${port}/api/webapp"
            changed=1
        fi
    fi

    _pasarguardbot_restart "$changed"
}

# ── Panel selection ───────────────────────────────────────────────────────────

select_panel() {
    local primary="$1" num custom target default_choice=1 bot_hint=""

    if [[ -n "$(pasarguardbot_cert_dir_for "$primary")" ]]; then
        default_choice=4
        bot_hint=" ${YELLOW}(detected in bot .env)${NC}"
    fi

    echo ""
    echo -e "  ${BOLD}Select deployment target:${NC}"
    echo ""
    echo -e "    ${GREEN}[1]${NC} Manual        ${DIM}→ /etc/autossl/certs/${primary}/${NC}"
    echo -e "    ${GREEN}[2]${NC} Marzban       ${DIM}→ /var/lib/marzban/certs/${primary}/${NC}"
    echo -e "    ${GREEN}[3]${NC} Pasarguard    ${DIM}→ /var/lib/pasarguard/certs/${primary}/${NC}"
    echo -e "    ${GREEN}[4]${NC} PasarguardBot ${DIM}→ /var/lib/pasarguardbot/certs/${primary}/${NC}${bot_hint}"
    echo -e "    ${GREEN}[5]${NC} PG-Node       ${DIM}→ /var/lib/pg-node/certs/${primary}/${NC}"
    echo ""

    while true; do
        read -rp "$(echo -e "  ${CYAN}›${NC} Choice ${DIM}[1-5, default ${default_choice}]${NC}: ")" num
        num="${num:-$default_choice}"
        case "$num" in
            1)
                PANEL_NAME="none"
                custom="$(prompt "Custom path (empty = /etc/autossl/certs/${primary}/)" "")"
                target="${custom:-/etc/autossl/certs/${primary}}"
                break
                ;;
            2) PANEL_NAME="marzban";       target="/var/lib/marzban/certs/${primary}"; break ;;
            3) PANEL_NAME="pasarguard";    target="/var/lib/pasarguard/certs/${primary}"; break ;;
            4) PANEL_NAME="pasarguardbot"; target="/var/lib/pasarguardbot/certs/${primary}"; break ;;
            5) PANEL_NAME="pg-node";       target="/var/lib/pg-node/certs/${primary}"; break ;;
            *) echo -e "  ${RED}✖${NC}  Invalid. Enter 1, 2, 3, 4, or 5." ;;
        esac
    done

    # A manual path inside a panel folder is treated as that panel.
    normalize_panel_target "$primary" "$target" "$PANEL_NAME"
    target="$PANEL_TARGET"

    can_create_dir "$target" || die "Cannot create: ${target}"
    ensure_dir "$target"
    PANEL_TARGET="$target"
    log INFO "Deploy target: ${PANEL_TARGET}"
}

# panel_post_deploy: hook for panel-specific steps after a successful deploy_certificates() call
panel_post_deploy() {
    local panel="$1" target="$2" primary="${3:-}" only_if_ours="${4:-0}"

    case "$panel" in
        pasarguardbot) _pasarguardbot_sync "$target" "$primary" "$only_if_ours" ;;
    esac
    return 0
}
