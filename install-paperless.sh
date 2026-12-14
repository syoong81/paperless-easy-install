#!/usr/bin/env bash
#
# install-paperless.sh - Install Paperless-ngx with a scan share, on Debian or Ubuntu.
#
# Run as root on a fresh Debian 12/13 or Ubuntu 24.04/26.04 machine, VM or Proxmox LXC
# container (proxmox-lxc.sh runs it for you):
#   sudo bash install-paperless.sh
#
# What it sets up:
#   - Docker, and Paperless-ngx with PostgreSQL and Redis (in /opt/paperless)
#   - a Samba share, \\SERVER\scans, that printers and scanners save scans to.
#     Paperless picks up every file saved there, reads it (OCR) and files it.
#   - sorting by client: run import-clients.py (or 'paperless-clients') with your
#     list of clients and printer serial numbers
#   - the ufw firewall, and all updates installed automatically every night
#
# Running it again is safe: passwords and documents are kept.
#
# Optional settings (put them in front of 'bash'):
#   OCR_LANGUAGE=eng           Language(s) for text recognition, e.g. eng+deu
#   SMB1=1                     Allow old printers that only speak SMB1/NTLMv1 (less secure)
#   SKIP_FIREWALL=1            Do not configure ufw (you handle the firewall yourself)
#   AUTO_UPDATES=0             Do not install updates automatically
#   UPDATE_TIME=03:00          When the nightly updates run (24-hour clock, server time)
#   PAPERLESS_TAG=latest       Paperless-ngx image version (default: latest)
#
# Logins (default: user 'admin' and share user 'scanner', with random passwords).
# Given here, they replace the current ones. Later: 'paperless-logins' shows or changes them.
#   ADMIN_USER=sheng  ADMIN_PASSWORD='...'     Paperless web login
#   SCAN_USER=scanner SCAN_PASSWORD='...'      Scan share login for the printers
#
set -euo pipefail

PAPERLESS_DIR=/opt/paperless
FILE_USER=scanner
SHARE_NAME=scans
WEB_PORT=8000
# Logins chosen with settings (empty: keep the saved ones, or make random ones).
NEW_ADMIN_USER="${ADMIN_USER:-}"
NEW_ADMIN_PASS="${ADMIN_PASSWORD:-}"
NEW_SCAN_USER="${SCAN_USER:-}"
NEW_SCAN_PASS="${SCAN_PASSWORD:-}"
unset ADMIN_USER SCAN_USER
CRED_FILE=/root/paperless-credentials.txt
SECRETS_FILE="$PAPERLESS_DIR/.secrets"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

OCR_LANGUAGE="${OCR_LANGUAGE:-eng}"
SMB1="${SMB1:-0}"
SKIP_FIREWALL="${SKIP_FIREWALL:-0}"
AUTO_UPDATES="${AUTO_UPDATES:-1}"
UPDATE_TIME="${UPDATE_TIME:-03:00}"
PAPERLESS_TAG="${PAPERLESS_TAG:-latest}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 0. Pre-flight checks
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Run this as root (sudo bash $0)."
[[ -r /etc/os-release ]] || die "Cannot read /etc/os-release."
# shellcheck disable=SC1091
. /etc/os-release
case "${ID:-}" in
  debian|ubuntu) ;;
  *) die "This script supports Debian and Ubuntu (found: ${ID:-unknown})." ;;
esac
case "$(uname -m)" in
  x86_64|aarch64) ;;
  *) die "Paperless-ngx needs a 64-bit Intel/AMD or ARM machine (found: $(uname -m))." ;;
esac
[[ "$UPDATE_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "UPDATE_TIME='$UPDATE_TIME' is not a time like 03:00 (24-hour clock)."
[[ "$OCR_LANGUAGE" =~ ^[a-z_]+(\+[a-z_]+)*$ ]] || die "OCR_LANGUAGE='$OCR_LANGUAGE' should look like eng or eng+deu."
for u in "$NEW_ADMIN_USER" "$NEW_SCAN_USER"; do
  [[ -z "$u" || "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "User name '$u': use lower-case letters, digits, - and _ only."
done
for p in "$NEW_ADMIN_PASS" "$NEW_SCAN_PASS"; do
  [[ -z "$p" ]] || (( ${#p} >= 8 )) || die "Passwords need at least 8 characters."
  [[ "$p" != *$'\n'* ]] || die "A password can't contain a line break."
done

IN_LXC=0
if systemd-detect-virt --container 2>/dev/null | grep -qx lxc; then IN_LXC=1; fi

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# 1. Packages
# ---------------------------------------------------------------------------
log "Installing packages"
apt-get update -q
apt-get install -y -q ca-certificates curl openssl samba python3 >/dev/null

# ---------------------------------------------------------------------------
# 2. Docker and Docker Compose
# ---------------------------------------------------------------------------
have_compose() { docker compose version >/dev/null 2>&1; }

log "Installing Docker"
if ! command -v docker >/dev/null; then
  apt-get install -y -q docker.io >/dev/null || die "Could not install Docker (docker.io)."
fi
systemctl enable --now docker >/dev/null 2>&1 || true
if ! have_compose; then
  # Ubuntu calls the Compose v2 package docker-compose-v2; Debian 13 calls it docker-compose.
  apt-get install -y -q docker-compose-v2 >/dev/null 2>&1 \
    || apt-get install -y -q docker-compose >/dev/null 2>&1 || true
fi
if ! have_compose; then
  # Older releases (Debian 12) only package Compose v1: use Docker's own repository.
  echo "Adding Docker's package repository for Docker Compose v2."
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc \
    || die "Could not download Docker's signing key."
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$ID ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -y -q docker-compose-plugin >/dev/null || die "Could not install Docker Compose."
fi
have_compose || die "Docker Compose v2 ('docker compose') is not working."
docker info >/dev/null 2>&1 || die "Docker is installed but not running. In a Proxmox LXC container, turn on the 'nesting' and 'keyctl' features (Options > Features), restart it and run this again."
echo "$(docker --version), $(docker compose version)"

# ---------------------------------------------------------------------------
# 3. Passwords (made once, kept on re-runs)
# ---------------------------------------------------------------------------
gen_pass() { openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c "$1"; }

mkdir -p "$PAPERLESS_DIR"
if [[ -f "$SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  . "$SECRETS_FILE"
fi
SECRET_KEY="${SECRET_KEY:-$(gen_pass 50)}"
DB_PASS="${DB_PASS:-$(gen_pass 32)}"
# Chosen logins (settings) win over saved ones, which win over new random ones.
ADMIN_SET=0
[[ -n "$NEW_ADMIN_PASS" ]] && ADMIN_SET=1
ADMIN_USER="${NEW_ADMIN_USER:-${ADMIN_USER:-admin}}"
ADMIN_PASS="${NEW_ADMIN_PASS:-${ADMIN_PASS:-$(gen_pass 16)}}"
SCAN_USER="${NEW_SCAN_USER:-${SCAN_USER:-scanner}}"
# Letters and digits only: some printers' address books don't accept symbols.
SCAN_PASS="${NEW_SCAN_PASS:-${SCAN_PASS:-$(gen_pass 16)}}"
umask 077
{
  echo "# Made by install-paperless.sh / paperless-logins. Re-runs read the passwords from it."
  for v in SECRET_KEY DB_PASS ADMIN_USER ADMIN_PASS SCAN_USER SCAN_PASS; do
    printf '%s=%q\n' "$v" "${!v}"
  done
} > "$SECRETS_FILE"
umask 022

# ---------------------------------------------------------------------------
# 4. File owner and folders
# ---------------------------------------------------------------------------
# '$FILE_USER' owns the scans on disk and Paperless runs as it. The share login
# ($SCAN_USER, set up by paperless-logins) is a separate account in its group.
log "Creating the '$FILE_USER' user and the Paperless folders"
if ! id "$FILE_USER" >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --home-dir "$PAPERLESS_DIR/consume" \
    --shell /usr/sbin/nologin "$FILE_USER"
fi
SCAN_UID=$(id -u "$FILE_USER")
SCAN_GID=$(id -g "$FILE_USER")

mkdir -p "$PAPERLESS_DIR"/{consume,data,media,export,pgdata,redisdata}
# Paperless runs as the scan user (USERMAP_UID), so it can read and remove what
# printers save to the share.
chown "$SCAN_UID:$SCAN_GID" "$PAPERLESS_DIR"/{consume,data,media,export}
chmod 2775 "$PAPERLESS_DIR/consume"

# ---------------------------------------------------------------------------
# 5. Paperless-ngx (Docker Compose)
# ---------------------------------------------------------------------------
log "Writing the Paperless-ngx configuration"
TIME_ZONE=$(timedatectl show -p Timezone --value 2>/dev/null || true)
[[ -n "$TIME_ZONE" ]] || TIME_ZONE=$(cat /etc/timezone 2>/dev/null || echo UTC)

cat > "$PAPERLESS_DIR/docker-compose.yml" <<EOF
# Written by install-paperless.sh. Running the script again rewrites this file.
services:
  broker:
    image: docker.io/library/redis:8
    restart: unless-stopped
    volumes:
      - ./redisdata:/data

  db:
    # Kept on PostgreSQL 17: a new major version needs a manual database upgrade.
    image: docker.io/library/postgres:17
    restart: unless-stopped
    volumes:
      - ./pgdata:/var/lib/postgresql/data
    env_file: db.env

  webserver:
    image: ghcr.io/paperless-ngx/paperless-ngx:$PAPERLESS_TAG
    restart: unless-stopped
    depends_on:
      - db
      - broker
    ports:
      - "$WEB_PORT:8000"
    volumes:
      - ./data:/usr/src/paperless/data
      - ./media:/usr/src/paperless/media
      - ./export:/usr/src/paperless/export
      - ./consume:/usr/src/paperless/consume
    env_file: paperless.env
EOF

umask 077
cat > "$PAPERLESS_DIR/db.env" <<EOF
POSTGRES_DB=paperless
POSTGRES_USER=paperless
POSTGRES_PASSWORD=$DB_PASS
EOF

cat > "$PAPERLESS_DIR/paperless.env" <<EOF
# Written by install-paperless.sh. Running the script again rewrites this file.
# All settings: https://docs.paperless-ngx.com/configuration/
USERMAP_UID=$SCAN_UID
USERMAP_GID=$SCAN_GID
PAPERLESS_REDIS=redis://broker:6379
PAPERLESS_DBHOST=db
PAPERLESS_DBPASS=$DB_PASS
PAPERLESS_SECRET_KEY=$SECRET_KEY
PAPERLESS_TIME_ZONE=$TIME_ZONE
PAPERLESS_OCR_LANGUAGE=$OCR_LANGUAGE
# The admin login is set up by 'paperless-logins' (see /root/paperless-credentials.txt).
# Scans saved in subfolders of the share are picked up too.
PAPERLESS_CONSUMER_RECURSIVE=true
# Files on disk are kept in a folder per client: media/documents/originals/CLIENT/YEAR/
PAPERLESS_FILENAME_FORMAT={{ correspondent }}/{{ created_year }}/{{ title }}
EOF
umask 022

log "Downloading and starting Paperless-ngx (the first time takes a few minutes)"
cd "$PAPERLESS_DIR"
docker compose pull -q || die "Could not download the Paperless-ngx images."
docker compose up -d --remove-orphans || die "Could not start Paperless-ngx. See: cd $PAPERLESS_DIR && docker compose logs"

printf 'Waiting for Paperless to start'
web_ok=0
for _ in $(seq 1 90); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEB_PORT/" || true)
  if [[ "$code" =~ ^(200|301|302)$ ]]; then web_ok=1; break; fi
  printf '.'; sleep 5
done
echo
if (( web_ok )); then
  echo "Paperless-ngx is running."
else
  warn "Paperless has not answered after 7 minutes. It may still be setting up its database."
  warn "Check with: cd $PAPERLESS_DIR && docker compose logs webserver"
fi

# ---------------------------------------------------------------------------
# 6. Samba share for scanners
# ---------------------------------------------------------------------------
log "Setting up the scan share (\\\\SERVER\\$SHARE_NAME)"
if [[ -f /etc/samba/smb.conf ]] && ! grep -q 'install-paperless.sh' /etc/samba/smb.conf; then
  cp /etc/samba/smb.conf /etc/samba/smb.conf.before-paperless
  echo "Saved the old Samba configuration as /etc/samba/smb.conf.before-paperless"
fi
if [[ "$SMB1" == "1" ]]; then
  smb_compat='   # SMB1=1: allow old printers that only speak SMB1 and NTLMv1 (less secure).
   server min protocol = NT1
   ntlm auth = ntlmv1-permitted'
else
  smb_compat='   # Printers that only speak SMB1 need SMB1=1 when running install-paperless.sh.
   server min protocol = SMB2_02'
fi
cat > /etc/samba/smb.conf <<EOF
# Written by install-paperless.sh. Running the script again rewrites this file.
[global]
   workgroup = WORKGROUP
   server string = Paperless scans
   server role = standalone server
   map to guest = never
   disable netbios = yes
   smb ports = 445
   load printers = no
   printing = bsd
   printcap name = /dev/null
   disable spoolss = yes
   log file = /var/log/samba/log.%m
   max log size = 1000
$smb_compat

# Scans saved here are picked up by Paperless-ngx, then removed from the share.
[$SHARE_NAME]
   path = $PAPERLESS_DIR/consume
   valid users = $SCAN_USER
   writable = yes
   browseable = yes
   force user = $FILE_USER
   force group = $FILE_USER
   create mask = 0664
   directory mask = 2775
   veto files = /._*/.DS_Store/Thumbs.db/desktop.ini/
   delete veto files = yes
EOF
testparm -s >/dev/null 2>&1 || die "The Samba configuration has an error: run 'testparm' to see it."
systemctl enable smbd >/dev/null 2>&1 || true
systemctl restart smbd
systemctl disable --now nmbd >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# 7. Helper commands
# ---------------------------------------------------------------------------
log "Adding the 'paperless-logins' and 'paperless-clients' commands, and setting up the logins"
install -m 0755 "$SCRIPT_DIR/paperless-logins.sh" /usr/local/bin/paperless-logins
ADMIN_SET=$ADMIN_SET /usr/local/bin/paperless-logins --apply
install -m 0644 "$SCRIPT_DIR/import-clients.py" "$PAPERLESS_DIR/import-clients.py"
[[ -f "$SCRIPT_DIR/clients.example.csv" ]] && install -m 0644 "$SCRIPT_DIR/clients.example.csv" "$PAPERLESS_DIR/clients.example.csv"
cat > /usr/local/bin/paperless-clients <<EOF
#!/usr/bin/env bash
# Added by install-paperless.sh: load the client / serial number list into Paperless.
#   paperless-clients /root/clients.csv            add or update clients and their serials
#   paperless-clients /root/clients.csv --dry-run  only show what would change
#   paperless-clients --retag                      sort documents already in Paperless again
set -euo pipefail
cd $PAPERLESS_DIR
if [[ "\${1:-}" == --retag ]]; then
  # Matches clients and third parties again. A client already set on a document is kept.
  exec docker compose exec -T webserver document_retagger -c -T --use-first
fi
[[ \$# -ge 1 ]] || { sed -n '2,5p' "\$0"; exit 1; }
# A token for the admin user (made the first time, the same one afterwards).
ADMIN_USER=\$(. $SECRETS_FILE && echo "\${ADMIN_USER:-admin}")
token=\$(docker compose exec -T --user paperless webserver python3 manage.py drf_create_token "\$ADMIN_USER" </dev/null 2>/dev/null | awk '/token/ {print \$3}')
[[ -n "\$token" ]] || { echo "Could not get an API token from Paperless. Is it running? (docker compose ps)" >&2; exit 1; }
PAPERLESS_URL=http://127.0.0.1:$WEB_PORT PAPERLESS_TOKEN="\$token" exec python3 $PAPERLESS_DIR/import-clients.py "\$@"
EOF
chmod 0755 /usr/local/bin/paperless-clients

if [[ -f "$SCRIPT_DIR/paperless-status.sh" ]]; then
  bash "$SCRIPT_DIR/paperless-status.sh" --install >/dev/null
fi

# ---------------------------------------------------------------------------
# 8. Firewall (ufw)
# ---------------------------------------------------------------------------
UFW_ACTIVE=0
if [[ "$SKIP_FIREWALL" != "1" ]]; then
  log "Configuring the firewall (ufw)"
  apt-get install -y -q ufw >/dev/null
  configure_ufw() {
    ufw default deny incoming >/dev/null || return 1
    ufw default allow outgoing >/dev/null || return 1
    ufw allow 22/tcp comment 'SSH' >/dev/null || return 1
    ufw allow 445/tcp comment 'Scan share (Samba)' >/dev/null || return 1
    # Docker opens its published ports itself; this rule documents it.
    ufw allow "$WEB_PORT/tcp" comment 'Paperless-ngx web' >/dev/null || return 1
    for p in 5353 5355 1900 137 138; do ufw deny "$p/udp" comment 'blocked quietly' >/dev/null || return 1; done
    ufw logging low >/dev/null || return 1
    ufw --force enable >/dev/null || return 1
    ufw status | grep -q '^Status: active'
  }
  if configure_ufw; then
    UFW_ACTIVE=1
  elif (( IN_LXC )); then
    ufw --force disable >/dev/null 2>&1 || true
    warn "ufw could not start in this container, so the firewall is off. Use the Proxmox firewall instead."
  else
    die "Could not set up the ufw firewall. Rerun with SKIP_FIREWALL=1 to skip it."
  fi
fi

# ---------------------------------------------------------------------------
# 9. Automatic updates
# ---------------------------------------------------------------------------
# The system's packages: unattended-upgrades installs all updates at UPDATE_TIME and
# reboots only when an update needs it. Paperless-ngx: new images are downloaded and
# started 30 minutes earlier.
UPGRADES_CONF=/etc/apt/apt.conf.d/52paperless-auto-updates
LISTS_DROPIN=/etc/systemd/system/apt-daily.timer.d/paperless-time.conf
UPGRADE_DROPIN=/etc/systemd/system/apt-daily-upgrade.timer.d/paperless-time.conf
if [[ "$AUTO_UPDATES" == "1" ]]; then
  log "Turning on automatic updates (every night at $UPDATE_TIME)"
  apt-get install -y -q unattended-upgrades >/dev/null
  if [[ "$ID" == ubuntu ]]; then
    updates_origin='"${distro_id}:${distro_codename}-updates";'
    origins_key=Allowed-Origins
  else
    updates_origin='"origin=Debian,codename=${distro_codename}-updates";'
    origins_key=Origins-Pattern
  fi
  cat > "$UPGRADES_CONF" <<EOF
// Added by install-paperless.sh: install all updates every night, reboot only if needed.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
Unattended-Upgrade::$origins_key { $updates_origin };
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "now";
EOF
  early=$(date -d "@$(( $(date -d "today $UPDATE_TIME" +%s) - 1800 ))" +%H:%M)
  mkdir -p "$(dirname "$LISTS_DROPIN")" "$(dirname "$UPGRADE_DROPIN")"
  printf '# Added by install-paperless.sh\n[Timer]\nOnCalendar=\nOnCalendar=*-*-* %s\nRandomizedDelaySec=0\nPersistent=true\n' "$early" > "$LISTS_DROPIN"
  printf '# Added by install-paperless.sh\n[Timer]\nOnCalendar=\nOnCalendar=*-*-* %s\nRandomizedDelaySec=0\nPersistent=true\n' "$UPDATE_TIME" > "$UPGRADE_DROPIN"

  cat > /etc/systemd/system/paperless-update.service <<EOF
[Unit]
Description=Update Paperless-ngx (added by install-paperless.sh)
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
WorkingDirectory=$PAPERLESS_DIR
ExecStart=/usr/bin/docker compose pull -q
ExecStart=/usr/bin/docker compose up -d --remove-orphans
ExecStart=/usr/bin/docker image prune -f
EOF
  cat > /etc/systemd/system/paperless-update.timer <<EOF
[Unit]
Description=Update Paperless-ngx every night (added by install-paperless.sh)

[Timer]
OnCalendar=*-*-* $early
Persistent=true

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer paperless-update.timer >/dev/null 2>&1 || true
  systemctl restart apt-daily.timer apt-daily-upgrade.timer paperless-update.timer 2>/dev/null || true
  echo "Paperless updates at $early, system updates at $UPDATE_TIME (server time zone: $TIME_ZONE)."
  [[ "$TIME_ZONE" == UTC || "$TIME_ZONE" == Etc/UTC ]] && \
    warn "The server's clock is on UTC. To use local time: timedatectl set-timezone Your/Zone (then run this script again)."
else
  rm -f "$UPGRADES_CONF" "$LISTS_DROPIN" "$UPGRADE_DROPIN"
  systemctl disable --now paperless-update.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/paperless-update.{service,timer}
  systemctl daemon-reload
fi

# ---------------------------------------------------------------------------
# 10. Summary
# ---------------------------------------------------------------------------
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}' || true)
IP=${IP:-SERVER-IP}

cat <<EOF

========================================================================
 Paperless-ngx is installed

 Web page      : http://$IP:$WEB_PORT
   User        : $ADMIN_USER
   Password    : $ADMIN_PASS

 Scan share    : \\\\$IP\\$SHARE_NAME   (smb://$IP/$SHARE_NAME)
   User        : $SCAN_USER
   Password    : $SCAN_PASS
                 Set this up as "scan to folder" (SMB) on each printer.

 These logins are saved in $CRED_FILE (root only).
 Choose your own: paperless-logins admin   and   paperless-logins share

 Sort by client: put your list in a CSV file (see $PAPERLESS_DIR/clients.example.csv),
                 then run:  paperless-clients /root/clients.csv
 Status        : paperless-status
 Files         : $PAPERLESS_DIR (back up this folder)
 Firewall      : $( (( UFW_ACTIVE )) && echo on || echo off )
 Auto updates  : $( [[ "$AUTO_UPDATES" == 1 ]] && echo "on (every night around $UPDATE_TIME)" || echo off )
========================================================================
EOF
