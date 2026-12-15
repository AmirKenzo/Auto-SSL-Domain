#!/usr/bin/env bash
# AutoSSL — automatic renewal (systemd timer, cron fallback)

AUTOSSL_BIN="/usr/local/bin/autossl"
AUTOSSL_UNIT="autossl-renew"
AUTOSSL_SERVICE_FILE="/etc/systemd/system/${AUTOSSL_UNIT}.service"
AUTOSSL_TIMER_FILE="/etc/systemd/system/${AUTOSSL_UNIT}.timer"
AUTOSSL_CRON_FILE="/etc/cron.d/autossl"

_has_systemd() {
    command_exists systemctl && [[ -d /run/systemd/system ]]
}

# _write_if_changed: write stdin to file only when the content differs; true if written
_write_if_changed() {
    local file="$1" tmp
    tmp="$(mktemp)"
    cat > "$tmp"
    if [[ -f "$file" ]] && cmp -s "$tmp" "$file"; then
        rm -f "$tmp"
        return 1
    fi
    mv "$tmp" "$file"
    chmod 644 "$file"
    return 0
}

# ensure_auto_renew: install (or refresh) the twice-daily `autossl renew` job.
# Safe to call often: renew only redeploys and restarts when a cert changed.
ensure_auto_renew() {
    local changed=0 minute

    [[ "$DRY_RUN" -eq 1 ]] && return 0
    [[ "$(id -u)" -eq 0 ]] || return 0
    [[ -x "$AUTOSSL_BIN" ]] || return 0

    if _has_systemd; then
        _write_if_changed "$AUTOSSL_SERVICE_FILE" <<EOF && changed=1
[Unit]
Description=AutoSSL certificate renewal
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
# acme.sh is found via \$HOME and snap certbot lives in /snap/bin
Environment=HOME=/root
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin
ExecStart=${AUTOSSL_BIN} renew
EOF
        _write_if_changed "$AUTOSSL_TIMER_FILE" <<EOF && changed=1
[Unit]
Description=Run AutoSSL certificate renewal twice a day

[Timer]
OnCalendar=*-*-* 03,15:00:00
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
        if [[ "$changed" -eq 1 ]] || ! systemctl is-enabled --quiet "${AUTOSSL_UNIT}.timer" 2>/dev/null; then
            systemctl daemon-reload
            systemctl enable --now "${AUTOSSL_UNIT}.timer" >/dev/null 2>&1 \
                && log INFO "Auto-renewal enabled (systemd timer ${AUTOSSL_UNIT}.timer)." \
                || log WARN "Could not enable ${AUTOSSL_UNIT}.timer — renew manually with: autossl renew"
        fi
        rm -f "$AUTOSSL_CRON_FILE"
        return 0
    fi

    if [[ -d /etc/cron.d ]]; then
        [[ -f "$AUTOSSL_CRON_FILE" ]] && return 0
        minute=$(( RANDOM % 60 ))
        printf '# AutoSSL — automatic certificate renewal\n%s 3,15 * * * root %s renew >/dev/null 2>&1\n' \
            "$minute" "$AUTOSSL_BIN" > "$AUTOSSL_CRON_FILE"
        chmod 644 "$AUTOSSL_CRON_FILE"
        log INFO "Auto-renewal enabled (${AUTOSSL_CRON_FILE})."
        return 0
    fi

    log WARN "No systemd or cron found — renew manually with: autossl renew"
    return 0
}

remove_auto_renew() {
    if _has_systemd; then
        systemctl disable --now "${AUTOSSL_UNIT}.timer" >/dev/null 2>&1 || true
    fi
    rm -f "$AUTOSSL_SERVICE_FILE" "$AUTOSSL_TIMER_FILE" "$AUTOSSL_CRON_FILE"
    if _has_systemd; then
        systemctl daemon-reload 2>/dev/null || true
    fi
    return 0
}
