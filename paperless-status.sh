#!/usr/bin/env bash
#
# paperless-status.sh - Show what's running on the Paperless-ngx server, its address
# and the scan share. Installed as /usr/local/bin/paperless-status.
#
#   bash paperless-status.sh --install   copy it to /usr/local/bin/paperless-status
#   paperless-status                     show the status
#
PAPERLESS_DIR=/opt/paperless
WEB_PORT=8000
SHARE_NAME=scans

if [[ "${1:-}" == --install ]]; then
  install -m 0755 "${BASH_SOURCE[0]}" /usr/local/bin/paperless-status
  echo "Installed /usr/local/bin/paperless-status"
  exit 0
fi

ok()  { printf '  \033[1;32m%-22s\033[0m %s\n' "$1" "$2"; }
bad() { printf '  \033[1;31m%-22s\033[0m %s\n' "$1" "$2"; }
svc() { systemctl is-active --quiet "$1"; }

IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}')
IP=${IP:-no network}

printf '\n \033[1mPaperless-ngx\033[0m  -  %s  -  %s\n\n' "$(hostname)" "$(date '+%Y-%m-%d %H:%M')"

if svc docker; then ok "Docker" "running"; else bad "Docker" "NOT running (systemctl start docker)"; fi
if command -v docker >/dev/null && [[ -f "$PAPERLESS_DIR/docker-compose.yml" ]]; then
  for c in webserver db broker; do
    state=$(cd "$PAPERLESS_DIR" && docker compose ps --format '{{.State}}' "$c" 2>/dev/null | head -n 1)
    case "$c" in webserver) label="Paperless" ;; db) label="Database" ;; broker) label="Redis" ;; esac
    if [[ "$state" == running ]]; then ok "$label" "running"; else bad "$label" "${state:-not running} (cd $PAPERLESS_DIR && docker compose up -d)"; fi
  done
fi
if svc smbd; then ok "Scan share (Samba)" "running"; else bad "Scan share (Samba)" "NOT running (systemctl restart smbd)"; fi

waiting=$(find "$PAPERLESS_DIR/consume" -type f 2>/dev/null | wc -l)
if (( waiting > 0 )); then
  printf '  %-22s %s\n' "Waiting in the share" "$waiting file(s) (being read, or rejected: see Paperless > File Tasks)"
fi

ADMIN_USER=$(. "$PAPERLESS_DIR/.secrets" 2>/dev/null && echo "${ADMIN_USER:-admin}")
SCAN_USER=$(. "$PAPERLESS_DIR/.secrets" 2>/dev/null && echo "${SCAN_USER:-scanner}")

cat <<EOF

  Web page     : http://$IP:$WEB_PORT   (user: ${ADMIN_USER:-admin})
  Scan share   : \\\\$IP\\$SHARE_NAME   (smb://$IP/$SHARE_NAME), user: ${SCAN_USER:-scanner}
  Logins       : paperless-logins   (shows the passwords; change them with: paperless-logins admin / share)
  Clients      : paperless-clients /root/clients.csv
  Logs         : cd $PAPERLESS_DIR && docker compose logs -f webserver

EOF
