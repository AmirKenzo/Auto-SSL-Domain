#!/usr/bin/env bash
# AutoSSL — certificate renewal (manual or from the auto-renew timer)

# _deployed_is_current: true when target already holds the issuer's current files
_deployed_is_current() {
    local target="$1"
    [[ -f "${target}/fullchain.pem" && -f "${target}/privkey.pem" ]] || return 1
    cmp -s "$SRC_FULLCHAIN" "${target}/fullchain.pem" || return 1
    cmp -s "$SRC_PRIVKEY" "${target}/privkey.pem" || return 1
    return 0
}

# _redeploy: copy the renewed certificate to target and run the panel hook,
# but only when the files changed (or --force), so the timer stays a no-op
_redeploy() {
    local primary="$1" target="$2" target_panel="$3" rc=0

    # Target is the issuer's own folder (e.g. SSL_CERTFILE=/etc/letsencrypt/live/...):
    # nothing to copy, and copying would replace its symlinks.
    if [[ "$(realpath -m "$target")" == "$(realpath -m "$(dirname "$SRC_FULLCHAIN")")" ]]; then
        log INFO "${target} is the issuer's folder — nothing to copy."
        panel_post_deploy "$target_panel" "$target" "$primary" 1
        return 0
    fi

    if [[ "$FORCE" -eq 0 && "$DRY_RUN" -eq 0 ]] && _deployed_is_current "$target"; then
        log INFO "${target} is already up to date."
        return 0
    fi

    set +e
    deploy_certificates "$SRC_FULLCHAIN" "$SRC_PRIVKEY" "$target" 0
    rc=$?
    set -e
    if [[ "$rc" -ne 0 ]]; then
        log ERROR "Redeploy failed: ${primary} → ${target}"
        return 1
    fi
    log INFO "Redeployed to ${target}"
    panel_post_deploy "$target_panel" "$target" "$primary" 1
    return 0
}

renew_one() {
    local primary="$1" rc=0 bot_dir=""

    unset domains panel deploy_path backend challenge dns_backend
    load_cert_state "$primary" || { log ERROR "Not tracked: ${primary}"; return 1; }

    string_to_domains "$domains"
    # keep the saved challenge settings when the state file is rewritten
    CHALLENGE_MODE="${challenge:-http}"
    DNS_BACKEND="${dns_backend:-}"
    detect_issuer "${backend:-auto}"

    case "$ISSUER_BACKEND" in
        certbot) renew_certbot "$primary" || return 1 ;;
        acme.sh) renew_acme_sh "$primary"   || return 1 ;;
    esac

    # Repair targets saved as a panel's root folder (e.g. Manual → /var/lib/pasarguardbot/certs/)
    if [[ -n "${deploy_path:-}" ]]; then
        normalize_panel_target "$primary" "$deploy_path" "${panel:-none}"
        panel="$PANEL_NAME"
        deploy_path="$PANEL_TARGET"
    fi

    # The bot's .env decides where it loads this domain's certificate from.
    bot_dir="$(pasarguardbot_cert_dir_for "$primary")"
    if [[ -n "$bot_dir" && ( -z "${deploy_path:-}" || "$bot_dir" == "$deploy_path" ) ]]; then
        panel="pasarguardbot"
        deploy_path="$bot_dir"
        bot_dir=""
    fi

    if [[ -n "${deploy_path:-}" ]]; then
        _redeploy "$primary" "$deploy_path" "${panel:-none}" || rc=1
    fi
    if [[ -n "$bot_dir" ]]; then
        _redeploy "$primary" "$bot_dir" "pasarguardbot" || rc=1
    fi
    [[ "$rc" -eq 0 ]] || return 1

    save_cert_state "$primary" "$domains" "${panel:-none}" "${deploy_path:-}" "$ISSUER_BACKEND"
    log INFO "Renewed: ${primary}"
}

renew_all() {
    local primary rc=0 found=0
    while IFS= read -r primary; do
        [[ -z "$primary" ]] && continue
        found=1
        # stdin is the domain list here; keep certbot/docker from reading it
        renew_one "$primary" </dev/null || rc=1
    done < <(list_tracked_domains)
    [[ "$found" -eq 0 ]] && die "No tracked certificates."
    return "$rc"
}
