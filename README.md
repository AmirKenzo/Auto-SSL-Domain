# AutoSSL

Production-ready **pure Bash** Let's Encrypt certificate automation with **Marzban**, **Pasarguard**, **PasarguardBot**, **PG-Node**, and manual deployment.

> No Python required — works on any Linux server with Bash.

## Features

- **Certificate issuance** via `certbot` or `acme.sh` (auto-detected)
- **Single domain**, **SAN (multiple domains)**, and **wildcard** (`*.example.com`)
- **DNS challenge** for wildcards with pluggable DNS providers (Cloudflare first)
- **Panel integration**: Marzban, Pasarguard, PasarguardBot, PG-Node, or manual/custom path
- **Interactive CLI** with numeric panel selection (1/2/3/4)
- **Automatic renewal** twice a day (systemd timer, cron fallback); `autossl renew` still works manually
- **Expiration checker**, logging, dry-run mode
- **Backup** existing certificates before overwrite

## Quick Install

```bash
# One-liner
bash <(curl -Ls https://raw.githubusercontent.com/AmirKenzo/Auto-SSL-Domain/main/scripts/install.sh)

# Or clone and install
git clone https://github.com/AmirKenzo/Auto-SSL-Domain.git
cd Auto-SSL-Domain
sudo bash scripts/install.sh
```

## Usage Examples

### Interactive issuance (default)

```bash
sudo autossl
sudo autossl issue
```

### Single domain

```bash
sudo autossl issue
# Enter: example.com
# Choice [1-5]: 2   (Marzban)
```

### Multiple domains (SAN)

```bash
sudo autossl issue
# Enter: example.com www.example.com api.example.com
```

### Normal domains — no API key (HTTP, default)

Port 80 must be free. No Cloudflare token needed.

```bash
sudo autossl issue
# Enter: example.com www.example.com
```

### Wildcard — manual DNS (no API key)

```bash
sudo autossl issue
# Enter: *.example.com example.com
# Add TXT record when prompted, then press Enter
```

### Wildcard — automatic DNS (optional Cloudflare API)

```bash
export CF_Token="your_cloudflare_api_token"
sudo autossl issue
# Enter: *.example.com example.com
```

### Force DNS challenge for normal domains

```bash
sudo autossl --dns issue
# Manual TXT if no API key, automatic if CF_Token is set
```

### Dry-run

```bash
sudo autossl --dry-run issue
```

### Force backend

```bash
sudo autossl --backend certbot issue
sudo autossl --backend acme.sh issue
```

### List certificates

```bash
sudo autossl list
```

Shows all certs, domains (SAN), panel path, expiry date and days remaining.

### Renew & check

```bash
sudo autossl renew
sudo autossl renew -d example.com
sudo autossl schedule     # install/refresh the auto-renew timer
sudo autossl check
sudo autossl check -d example.com --warn-days 14
```

### Update & uninstall

```bash
sudo autossl update       # pull latest from GitHub
sudo autossl uninstall    # remove tool (asks before deleting config)
```

## Deployment Paths

| Panel         | Path                                        |
|---------------|----------------------------------------------|
| Marzban       | `/var/lib/marzban/certs/<domain>/`          |
| Pasarguard    | `/var/lib/pasarguard/certs/<domain>/`       |
| PasarguardBot | `/var/lib/pasarguardbot/certs/<domain>/`    |
| PG-Node       | `/var/lib/pg-node/certs/<domain>/`          |
| None          | `/etc/autossl/certs/<domain>/` or custom    |

Each domain folder:

```
fullchain.pem
privkey.pem
```

### PasarguardBot

Unlike Marzban/Pasarguard, selecting **PasarguardBot** also wires the certificate into the bot itself:

- If PasarguardBot is installed at `/opt/pasarguardbot` (its `.env` file exists), AutoSSL sets `SSL_CERTFILE` and `SSL_KEYFILE` in `/opt/pasarguardbot/.env` to point at the deployed `fullchain.pem`/`privkey.pem`.
- If `WEBAPP_URL` is still empty, it is set to `https://<domain>:<FASTAPI_PORT>/api/webapp`. An existing value (e.g. a reverse-proxy URL) is never changed.
- Then only the bot is restarted (recreated when `.env` changed), without tailing logs, so it also works from the timer.
- If PasarguardBot isn't found at that path, AutoSSL only deploys the cert files and logs a message asking you to set `SSL_CERTFILE`/`SSL_KEYFILE` manually.
- On `autossl renew` the bot's `.env` is the source of truth: if `SSL_CERTFILE` points at this domain, the renewed cert is copied there even if the domain was issued with another target. A manual path such as `/var/lib/pasarguardbot/certs/` is mapped to `/var/lib/pasarguardbot/certs/<domain>/` and the saved state is fixed.
- When issuing, option `[4]` becomes the default if the bot's `.env` already points at this domain.

## Cloudflare API (optional)

Never required. Without API key, DNS challenges use **manual TXT records**.

Set API key only if you want automatic DNS:

```bash
export CF_Token="your_api_token"
# or edit /etc/autossl/cloudflare.ini (uncomment and set token)
```

## Renewal

Installing AutoSSL, issuing or renewing sets up `autossl-renew.timer`, which runs `autossl renew` twice a day (`/etc/cron.d/autossl` on systems without systemd). A certificate is only redeployed, and its panel restarted, when the files actually changed, so the timer is a no-op most of the time.

```bash
sudo autossl renew                     # renew now
sudo autossl renew -d example.com
systemctl list-timers autossl-renew    # next scheduled run
```

## Project Structure

```
autossl.sh
lib/
├── common.sh
├── domain.sh
├── dns.sh
├── issuer.sh
├── deploy.sh
├── backup.sh
├── panels.sh
├── state.sh
├── expiration.sh
├── renewal.sh
└── schedule.sh
scripts/install.sh
```

## Adding a DNS Provider

1. Add `detect_dns_yourprovider()` in `lib/dns.sh`
2. Call it from `detect_dns_provider()`

## Logs & State

| Path | Purpose |
|------|---------|
| `/var/log/autossl/autossl.log` | Main log |
| `/etc/autossl/state/<domain>.conf` | Per-domain state |

## Requirements

- Linux (Debian/Ubuntu, RHEL, Arch, …)
- **Bash 4+** (pre-installed on all Linux servers)
- `certbot` or `acme.sh`
- `openssl`, `curl`, `socat`, `dig`
- Root/sudo access

## License

MIT
