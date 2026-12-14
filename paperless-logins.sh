#!/usr/bin/env bash
#
# paperless-logins.sh - Show or change the Paperless admin login and the scan share login.
# Installed as /usr/local/bin/paperless-logins by install-paperless.sh.
#
#   paperless-logins                 show both logins
#   paperless-logins admin           change the Paperless admin user name and/or password
#   paperless-logins share           change the scan share user name and/or password
#
# Without --user/--password it asks. With them it doesn't ask:
#   paperless-logins admin --user sheng --password 'My password'
#   paperless-logins share --password Scan2026
# Leave a question empty to keep what's there now.
#
# (install-paperless.sh runs 'paperless-logins --apply' to set the logins up.)
#
set -euo pipefail

PAPERLESS_DIR=/opt/paperless
SECRETS_FILE="$PAPERLESS_DIR/.secrets"
CRED_FILE=/root/paperless-credentials.txt
FILE_USER=scanner      # owns the scans on disk; Samba saves every file as this user
SHARE_NAME=scans
WEB_PORT=8000

warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run this as root."
[[ -f "$SECRETS_FILE" ]] || die "$SECRETS_FILE not found. Run install-paperless.sh first."

# shellcheck disable=SC1090
. "$SECRETS_FILE"
ADMIN_USER="${ADMIN_USER:-admin}"
SCAN_USER="${SCAN_USER:-scanner}"

save_secrets() {
  local tmp="$SECRETS_FILE.new" v
  ( umask 077
    echo "# Made by install-paperless.sh / paperless-logins. Re-runs read the passwords from it."
    for v in SECRET_KEY DB_PASS ADMIN_USER ADMIN_PASS SCAN_USER SCAN_PASS; do
      printf '%s=%q\n' "$v" "${!v}"
    done ) > "$tmp"
  mv "$tmp" "$SECRETS_FILE"
}

server_ip() {
  local ip
  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}')
  echo "${ip:-SERVER-IP}"
}

write_creds() {
  local ip; ip=$(server_ip)
  ( umask 077
    cat > "$CRED_FILE" <<EOF
Paperless-ngx (written by paperless-logins; change them with: paperless-logins)

Web page   : http://$ip:$WEB_PORT
User       : $ADMIN_USER
Password   : $ADMIN_PASS

Scan share for printers (SMB / "scan to folder"):
  Address  : \\\\$ip\\$SHARE_NAME      (some printers want: smb://$ip/$SHARE_NAME)
  User     : $SCAN_USER
  Password : $SCAN_PASS
EOF
  )
}

valid_user() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }

# --- Paperless admin -------------------------------------------------------
# Creates the user if it's missing. Sets the password only when $1 is "set", so a
# password changed in the Paperless web page isn't put back by a re-run.
apply_admin() {
  local mode=$1 u p
  u=$(printf '%s' "$ADMIN_USER" | base64 -w0)
  p=$(printf '%s' "$ADMIN_PASS" | base64 -w0)
  # The script goes in on stdin, so the password never shows in a process list.
  (cd "$PAPERLESS_DIR" && docker compose exec -T webserver python3 manage.py shell) <<EOF 2>/dev/null | tail -n 1
import base64
from django.contrib.auth.models import User
name = base64.b64decode("$u").decode()
password = base64.b64decode("$p").decode()
user, created = User.objects.get_or_create(username=name)
if created or "$mode" == "set":
    user.set_password(password)
user.is_active = user.is_staff = user.is_superuser = True
user.save()
print("created" if created else ("password set" if "$mode" == "set" else "kept"))
EOF
}

# --- Scan share --------------------------------------------------------------
# The share login is its own system account (no shell, no home), in the scanner
# group. Samba saves every file as $FILE_USER, so Paperless can read and remove it.
apply_share() {
  if ! id "$SCAN_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir "$PAPERLESS_DIR/consume" \
      --gid "$FILE_USER" --shell /usr/sbin/nologin "$SCAN_USER"
  fi
  printf '%s\n%s\n' "$SCAN_PASS" "$SCAN_PASS" | smbpasswd -s -a "$SCAN_USER" >/dev/null
  smbpasswd -e "$SCAN_USER" >/dev/null
  # Only this one user may use the share: remove any older share login from Samba.
  local u
  for u in $(pdbedit -L 2>/dev/null | cut -d: -f1); do
    [[ "$u" == "$SCAN_USER" ]] || smbpasswd -x "$u" >/dev/null 2>&1 || true
  done
  sed -i "s/^\(\s*valid users\s*=\).*/\1 $SCAN_USER/" /etc/samba/smb.conf
  systemctl reload smbd 2>/dev/null || systemctl restart smbd
}

ask_value() {  # ask_value "question" current -> new value or current
  local answer
  read -r -p "$1 [$2]: " answer
  echo "${answer:-$2}"
}

ask_password() {  # ask_password "what" -> new password, or empty to keep
  local p1 p2
  while true; do
    read -r -s -p "New password for $1 (empty: keep the current one): " p1; echo >&2
    [[ -z "$p1" ]] && { echo ""; return; }
    read -r -s -p "The same password again: " p2; echo >&2
    [[ "$p1" == "$p2" ]] && { echo "$p1"; return; }
    echo "They don't match. Try again." >&2
  done
}

check_password() {  # check_password what password
  [[ "$2" != *$'\n'* ]] || die "A password can't contain a line break."
  (( ${#2} >= 8 )) || die "The $1 password needs at least 8 characters."
}

show() {
  write_creds
  cat "$CRED_FILE"
  echo
  echo "Change them with: paperless-logins admin   or   paperless-logins share"
}

change() {
  local which=$1; shift
  local new_user="" new_pass=""
  while (( $# )); do
    case "$1" in
      --user) new_user=${2:-}; shift 2 ;;
      --password) new_pass=${2:-}; shift 2 ;;
      *) die "Unknown option: $1" ;;
    esac
  done
  if [[ -z "$new_user$new_pass" ]]; then
    [[ -t 0 ]] || die "Give --user and/or --password, or run it in a terminal to be asked."
    if [[ "$which" == admin ]]; then
      new_user=$(ask_value "Paperless admin user name" "$ADMIN_USER")
      new_pass=$(ask_password "the Paperless admin")
    else
      new_user=$(ask_value "Scan share user name" "$SCAN_USER")
      new_pass=$(ask_password "the scan share")
    fi
  fi

  if [[ "$which" == admin ]]; then
    if [[ -n "$new_user" && "$new_user" != "$ADMIN_USER" ]]; then
      valid_user "$new_user" || die "User names: lower-case letters, digits, - and _ only."
      [[ -n "$new_pass" ]] || die "A new admin user needs a password too."
      echo "Note: the old admin user '$ADMIN_USER' stays in Paperless. Remove it in Paperless (Settings > Users & Groups) if you don't need it."
      ADMIN_USER=$new_user
    fi
    if [[ -n "$new_pass" ]]; then check_password admin "$new_pass"; ADMIN_PASS=$new_pass; fi
    save_secrets
    result=$(apply_admin set)
    [[ -n "$result" ]] || die "Could not reach Paperless to set the login. Is it running? (cd $PAPERLESS_DIR && docker compose ps)"
    echo "Paperless admin '$ADMIN_USER': $result"
  else
    if [[ -n "$new_user" && "$new_user" != "$SCAN_USER" ]]; then
      valid_user "$new_user" || die "User names: lower-case letters, digits, - and _ only."
      SCAN_USER=$new_user
    fi
    if [[ -n "$new_pass" ]]; then
      check_password "share" "$new_pass"
      [[ "$new_pass" =~ ^[A-Za-z0-9]+$ ]] || warn "Some printers don't accept symbols or spaces in passwords. If a printer can't connect, use letters and digits only."
      SCAN_PASS=$new_pass
    fi
    save_secrets
    apply_share
    echo "Scan share login: $SCAN_USER (now in use; update it on each printer)"
  fi
  write_creds
}

case "${1:-show}" in
  show) show ;;
  admin|share) change "$@" ;;
  --apply)
    # Used by install-paperless.sh. ADMIN_SET=1: also set the admin password.
    save_secrets
    apply_share
    result=$(apply_admin "$([[ "${ADMIN_SET:-0}" == 1 ]] && echo set || echo keep)")
    if [[ -n "$result" ]]; then
      echo "Paperless admin '$ADMIN_USER': $result"
    else
      warn "Could not set up the Paperless admin login yet. Once Paperless runs: paperless-logins admin"
    fi
    write_creds
    ;;
  -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "Unknown command '$1'. Use: paperless-logins [admin|share]" ;;
esac
