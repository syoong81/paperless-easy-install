#!/usr/bin/env bash
#
# paperless-status.sh - A status screen for the Paperless-ngx server's console, like
# the Home Assistant OS console and savapage-easy-install's: what is running, the IP
# address, the version, the web address and the scan share. It is shown above the
# login prompt, after logging in, and when the Proxmox console opens.
#
# Usage:
#   paperless-status             Show the status
#   bash paperless-status.sh --install   Set up the console screen (as root)
#   bash paperless-status.sh --remove    Remove it again
#
# --install copies this script to /usr/local/bin/paperless-status and adds:
#   /etc/systemd/system/paperless-status.{service,timer}  refreshes the screen every minute
#   /etc/issue.d/50-paperless.issue                      the text above the login prompt
#   /etc/profile.d/zz-paperless-status.sh                shows the status after logging in
#   /etc/systemd/system/getty@tty1.service.d/paperless-clear.conf
#                     (VMs only) clears the screen before the login prompt
#
set -uo pipefail

BIN=/usr/local/bin/paperless-status
UNIT_DIR=/etc/systemd/system
ISSUE_FILE=/etc/issue.d/50-paperless.issue
PROFILE_FILE=/etc/profile.d/zz-paperless-status.sh
TTY1_DROPIN=/etc/systemd/system/getty@tty1.service.d/paperless-clear.conf
PAPERLESS_DIR=/opt/paperless
WEB_PORT=8000
SHARE_NAME=scans

# ---------------------------------------------------------------------------
# Collect the status
# ---------------------------------------------------------------------------
unit_state() {  # "running" or the unit's state
  local s
  s=$(systemctl is-active "$1" 2>/dev/null) || true
  case "$s" in
    active) echo running ;;
    "")     echo "not installed" ;;
    *)      echo "$s" ;;
  esac
}

container_state() {  # state of a Paperless container (webserver, db, broker)
  local s=""
  if command -v docker >/dev/null && [[ -f "$PAPERLESS_DIR/docker-compose.yml" ]]; then
    s=$(cd "$PAPERLESS_DIR" && docker compose ps --format '{{.State}}' "$1" 2>/dev/null | head -n 1)
  fi
  echo "${s:-stopped}"
}

collect() {
  IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}')
  IP=${IP:-no network}
  NAME="$(hostname -s)"

  VERSION=""
  if command -v docker >/dev/null && [[ -f "$PAPERLESS_DIR/docker-compose.yml" ]]; then
    local id
    id=$(cd "$PAPERLESS_DIR" && docker compose ps -q webserver 2>/dev/null | head -n 1)
    [[ -n "$id" ]] && VERSION=$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$id" 2>/dev/null)
  fi
  [[ "$VERSION" == "<no value>" ]] && VERSION=""

  OS_NAME="Linux"
  if [[ -r /etc/os-release ]]; then
    OS_NAME=$(. /etc/os-release; echo "${NAME:-Linux} ${VERSION_ID:-}")
  fi

  WEB_STATE=$(container_state webserver)
  DB_STATE=$(container_state db)
  SMB_STATE=$(unit_state smbd)
  if grep -qs '^ENABLED=yes' /etc/ufw/ufw.conf; then FIREWALL=on; else FIREWALL=off; fi
  SCAN_USER=$(. "$PAPERLESS_DIR/.secrets" 2>/dev/null && echo "${SCAN_USER:-scanner}")
  SCAN_USER=${SCAN_USER:-scanner}
  ADMIN_USER=$(. "$PAPERLESS_DIR/.secrets" 2>/dev/null && echo "${ADMIN_USER:-admin}")
  ADMIN_USER=${ADMIN_USER:-admin}
}

# The screen as plain text. It holds nothing that changes every minute, so the
# login prompt is only redrawn when something real changes.
render() {
  cat <<EOF

 Paperless-ngx Document Server${VERSION:+ $VERSION}
 $OS_NAME
 ----------------------------------------------------------------
 Paperless     : $(printf '%-20s' "$WEB_STATE") Database : $DB_STATE
 Scan share    : $(printf '%-20s' "$SMB_STATE") Firewall : $FIREWALL
 Name          : $(printf '%-20s' "$NAME") IP       : $IP

 Web page      : http://$IP:$WEB_PORT   (user: $ADMIN_USER)
 Scan share    : \\\\$IP\\$SHARE_NAME   (user: $SCAN_USER)
                 smb://$IP/$SHARE_NAME
 ----------------------------------------------------------------

EOF
}

show() {
  collect
  local uptime_text waiting
  uptime_text=$(uptime -p 2>/dev/null | sed 's/^up //')
  if [[ -t 1 ]]; then
    # Color the states on a terminal: green for running/on, yellow otherwise.
    render | sed -E \
      -e 's/(: )(running|on)( |$)/\1\x1b[1;32m\2\x1b[0m\3/g' \
      -e 's/(: )(stopped|exited|restarting|created|paused|dead|failed|inactive|activating|deactivating|not installed|off|no network)( |$)/\1\x1b[1;33m\2\x1b[0m\3/g' \
      -e 's/^( Paperless-ngx Document Server.*)$/\x1b[1m\1\x1b[0m/' | sed '$d'
  else
    render | sed '$d'
  fi
  waiting=$(find "$PAPERLESS_DIR/consume" -type f 2>/dev/null | wc -l)
  if (( waiting > 0 )); then
    echo " Waiting in the share: $waiting file(s) (being read, or rejected: see Paperless > File Tasks)"
  fi
  echo " Up $uptime_text. Logins: paperless-logins. Clients: paperless-clients FILE.csv"
  echo " Logs: cd $PAPERLESS_DIR && docker compose logs -f webserver"
  echo
}

# Write the login-prompt text, and redraw the prompt only if it changed.
update_issue() {
  collect
  mkdir -p "$(dirname "$ISSUE_FILE")"
  local new
  new=$(render | sed 's/\\/\\\\/g')   # agetty treats backslashes as escapes
  if [[ ! -f "$ISSUE_FILE" ]] || [[ "$(cat "$ISSUE_FILE")" != "$new" ]]; then
    printf '%s\n' "$new" > "$ISSUE_FILE"
    redraw_screen
    /sbin/agetty --reload 2>/dev/null || true
  fi
}

# On a VM's screen (tty1), start the login prompt again so it clears the screen and
# shows only the status screen. Skipped while someone is logged in there.
redraw_screen() {
  [[ -f "$TTY1_DROPIN" ]] || return 0
  who 2>/dev/null | awk '{print $2}' | grep -qx tty1 && return 0
  systemctl restart getty@tty1.service 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Install / remove
# ---------------------------------------------------------------------------
need_root() { [[ $EUID -eq 0 ]] || { echo "Run this as root: sudo bash $0 $1" >&2; exit 1; }; }

install_screen() {
  need_root --install
  install -m 0755 "$0" "$BIN"

  cat > "$UNIT_DIR/paperless-status.service" <<EOF
[Unit]
Description=Update the Paperless-ngx status on the console login screen
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=$BIN --update-issue
EOF

  cat > "$UNIT_DIR/paperless-status.timer" <<'EOF'
[Unit]
Description=Refresh the Paperless-ngx console status every minute

[Timer]
OnBootSec=30s
OnUnitActiveSec=1min
AccuracySec=5s

[Install]
WantedBy=timers.target
EOF

  cat > "$PROFILE_FILE" <<EOF
# Show the Paperless-ngx status after logging in (added by paperless-status.sh).
# On the console (not SSH), clear the screen first so only the status shows.
case "\$-" in
  *i*)
    if [ -z "\${SSH_CONNECTION:-}\${SSH_TTY:-}" ]; then
      case "\$(tty 2>/dev/null)" in
        /dev/console|/dev/tty[0-9]*) printf '\033[3J\033[H\033[2J' ;;
      esac
    fi
    [ -x $BIN ] && $BIN
    ;;
esac
EOF
  chmod 0644 "$PROFILE_FILE"

  # VM / physical machine: clear the screen (tty1) before the login prompt, so old
  # boot messages don't sit above the status screen. Not in containers.
  if ! systemd-detect-virt -cq 2>/dev/null && systemctl cat getty@tty1.service >/dev/null 2>&1; then
    mkdir -p "$(dirname "$TTY1_DROPIN")"
    cat > "$TTY1_DROPIN" <<'EOF'
# Added by paperless-status.sh: clear the screen before the login prompt.
[Service]
ExecStart=
ExecStart=-/sbin/agetty -o '-- \\u' --noreset - $TERM
EOF
  fi

  systemctl daemon-reload
  systemctl enable --now paperless-status.timer >/dev/null 2>&1
  rm -f "$ISSUE_FILE"   # so update_issue writes it and redraws the screen
  update_issue
  echo "Paperless-ngx console status screen installed. Show it any time with: paperless-status"
}

remove_screen() {
  need_root --remove
  systemctl disable --now paperless-status.timer >/dev/null 2>&1 || true
  rm -f "$UNIT_DIR/paperless-status.service" "$UNIT_DIR/paperless-status.timer" \
        "$ISSUE_FILE" "$PROFILE_FILE" "$BIN" "$TTY1_DROPIN"
  rmdir /etc/issue.d "$(dirname "$TTY1_DROPIN")" 2>/dev/null || true
  systemctl daemon-reload
  /sbin/agetty --reload 2>/dev/null || true
  echo "Paperless-ngx console status screen removed."
}

case "${1:-}" in
  --install)      install_screen ;;
  --remove)       remove_screen ;;
  --update-issue) need_root --update-issue; update_issue ;;
  ""|--show)      show ;;
  *) echo "Usage: paperless-status [--install | --remove]" >&2; exit 2 ;;
esac
