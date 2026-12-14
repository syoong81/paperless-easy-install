#!/usr/bin/env bash
#
# proxmox-lxc.sh - Create a new Proxmox LXC container with Paperless-ngx and a scan share.
#
# Run this on the Proxmox HOST (Node > Shell in the web UI), as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
# or from a copy of this repository: bash paperless-easy-install/proxmox-lxc.sh
#
# It downloads the official Debian (or Ubuntu) container template, creates an
# unprivileged container with the features Docker needs (nesting, keyctl), copies
# this repository into it and runs install-paperless.sh there.
#
# Console login, like the community-scripts containers:
#   - No var_password (default): the Proxmox console opens a root shell with the
#     Paperless status screen. The root password is empty, so SSH needs a key.
#   - var_password=...: the console asks for that password.
#
# With no settings, it shows a menu: use the defaults, or choose them.
#
# Optional settings (put them in front of 'bash'; any of them skips the menu):
#   var_menu=1              Show the menu anyway (var_menu=0: never show it)
#   var_os=debian           debian (default) or ubuntu
#   var_version=13          Debian: 13 (default) or 12. Ubuntu: 26.04 (default) or 24.04
#   var_ctid=130            Container ID (default: next free ID)
#   var_hostname=paperless  Container name and hostname
#   var_cpu=2               CPU cores
#   var_ram=3072            Memory in MB
#   var_swap=1024           Swap in MB
#   var_disk=32             Disk size in GB (scans are kept here)
#   var_storage=local-lvm   Storage for the container
#   var_bridge=vmbr0        Network bridge
#   var_password=...        Root password (default: none, with automatic console login)
#   var_sshkey=/root/.ssh/id_ed25519.pub   Public key for SSH logins as root (optional)
#
# Install options passed on to install-paperless.sh:
#   OCR_LANGUAGE=eng  SMB1=1  SKIP_FIREWALL=1  AUTO_UPDATES=0  UPDATE_TIME=03:00
#   ADMIN_USER=admin ADMIN_PASSWORD=...   Paperless web login (default: random password)
#   SCAN_USER=scanner SCAN_PASSWORD=...   Scan share login    (default: random password)
#
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/syoong81/paperless-easy-install.git}"
REPO_DIR="/root/paperless-easy-install"
REPO_FILES=(install-paperless.sh paperless-status.sh paperless-logins.sh import-clients.py clients.example.csv)

# The repository this script was started from, if any (then nothing is downloaded).
SRC_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "$(dirname "${BASH_SOURCE[0]}")/install-paperless.sh" ]]; then
  SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi

SHOW_MENU=1
for v in var_os var_version var_ctid var_hostname var_cpu var_ram var_swap var_disk var_storage \
         var_bridge var_password var_sshkey OCR_LANGUAGE SMB1 SKIP_FIREWALL AUTO_UPDATES UPDATE_TIME \
         ADMIN_USER ADMIN_PASSWORD SCAN_USER SCAN_PASSWORD; do
  [[ -n "${!v:-}" ]] && SHOW_MENU=0
done
case "${var_menu:-}" in 0) SHOW_MENU=0 ;; 1) SHOW_MENU=1 ;; esac

var_os="${var_os:-debian}"
var_hostname="${var_hostname:-paperless}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-3072}"
var_swap="${var_swap:-1024}"
var_disk="${var_disk:-32}"
var_bridge="${var_bridge:-vmbr0}"
var_password="${var_password:-}"
OCR_LANGUAGE="${OCR_LANGUAGE:-eng}"
SMB1="${SMB1:-0}"
SKIP_FIREWALL="${SKIP_FIREWALL:-0}"
AUTO_UPDATES="${AUTO_UPDATES:-1}"
UPDATE_TIME="${UPDATE_TIME:-03:00}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"
SCAN_USER="${SCAN_USER:-scanner}"
SCAN_PASSWORD="${SCAN_PASSWORD:-}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Pre-flight checks
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Run this on the Proxmox host as root."
for cmd in pct pveam pvesh pvesm; do
  command -v "$cmd" >/dev/null || die "'$cmd' not found. Run this on the Proxmox host (Node > Shell), not inside a container."
done

# ---------------------------------------------------------------------------
# Settings menu (whiptail)
# ---------------------------------------------------------------------------
wt() { whiptail --backtitle "paperless-easy-install" --title "Paperless-ngx LXC container" "$@" 3>&1 1>&2 2>&3; }
cancelled() { clear; echo "Cancelled. Nothing was changed."; exit 0; }
pick_from() {
  local question=$1; shift
  if (( $# == 1 )); then echo "$1"; return 0; fi
  local items=() i
  for i in "$@"; do items+=("$i" ""); done
  wt --menu "$question" 16 60 6 "${items[@]}"
}

ask_password() {  # ask_password "what" -> password (empty: random), asked twice
  local p1 p2
  while true; do
    p1=$(wt --passwordbox "Password for $1 (at least 8 characters).\n\nLeave it empty for a random one (shown at the end)." 11 64) || cancelled
    [[ -z "$p1" ]] && { echo ""; return; }
    if (( ${#p1} < 8 )); then wt --msgbox "At least 8 characters, please." 8 50; continue; fi
    p2=$(wt --passwordbox "The same password again" 8 64) || cancelled
    [[ "$p1" == "$p2" ]] && { echo "$p1"; return; }
    wt --msgbox "The passwords don't match. Try again." 8 50
  done
}

logins_menu() {
  ADMIN_USER=$(wt --inputbox "Paperless web login: user name" 8 60 "$ADMIN_USER") || cancelled
  ADMIN_PASSWORD=$(ask_password "the Paperless web login ($ADMIN_USER)")
  SCAN_USER=$(wt --inputbox "Scan share login (what the printers use): user name" 8 64 "$SCAN_USER") || cancelled
  SCAN_PASSWORD=$(ask_password "the scan share ($SCAN_USER).\nLetters and digits only work on every printer")
}

settings_menu() {
  local choice os
  choice=$(wt --menu "Create a new Proxmox LXC container with Paperless-ngx and a scan share.\n\nDefault settings: Debian 13, unprivileged, 2 cores, 3 GB RAM, 32 GB disk, DHCP on vmbr0, firewall on, all updates installed every night at 03:00, no root password (the Proxmox console opens straight to the status screen)." 19 72 2 \
    default  "Use the default settings" \
    advanced "Choose the settings") || cancelled
  if [[ "$choice" != advanced ]]; then
    if wt --yesno "Choose the logins now?\n\n - the Paperless web login\n - the scan share login the printers use\n\nNo: user 'admin' and share user 'scanner', with random passwords shown at the end. You can change them later with 'paperless-logins'." 15 70; then
      logins_menu
    fi
    return 0
  fi

  os=$(wt --radiolist "Operating system (Space to select, Enter to continue)" 13 66 4 \
    debian-13    "Debian 13 (trixie)" ON \
    debian-12    "Debian 12 (bookworm)" OFF \
    ubuntu-26.04 "Ubuntu 26.04 LTS" OFF \
    ubuntu-24.04 "Ubuntu 24.04 LTS" OFF) || cancelled
  var_os=${os%%-*}; var_version=${os#*-}

  var_ctid=$(wt --inputbox "Container ID" 8 60 "$(pvesh get /cluster/nextid)") || cancelled
  var_hostname=$(wt --inputbox "Container name (also its hostname)" 8 60 "$var_hostname") || cancelled
  var_cpu=$(wt --inputbox "CPU cores (more = faster text recognition)" 8 60 "$var_cpu") || cancelled
  var_ram=$(wt --inputbox "Memory in MB (at least 2048)" 8 60 "$var_ram") || cancelled
  var_swap=$(wt --inputbox "Swap in MB" 8 60 "$var_swap") || cancelled
  var_disk=$(wt --inputbox "Disk size in GB (all scans are kept here)" 8 60 "$var_disk") || cancelled
  # shellcheck disable=SC2046
  var_storage=$(pick_from "Storage for the container" \
    $(pvesm status -content rootdir 2>/dev/null | awk 'NR > 1 && $3 == "active" {print $1}')) || cancelled
  # shellcheck disable=SC2046
  var_bridge=$(pick_from "Network bridge" \
    $(ip -o link show type bridge | awk -F': ' '{print $2}' | sed 's/@.*//' | grep -v '^fwbr')) || cancelled

  logins_menu

  var_password=$(wt --passwordbox "Root password (at least 5 characters).\n\nLeave it empty for no password: the Proxmox console then opens straight to a root shell with the Paperless status." 12 64) || cancelled

  OCR_LANGUAGE=$(wt --inputbox "Language(s) of your documents, for text recognition.\n\neng = English. Several: eng+deu" 11 60 "$OCR_LANGUAGE") || cancelled
  if wt --defaultno --yesno "Allow old printers that only support SMB1 for scan to folder?\n\n(Less secure. Only turn this on if a printer can't connect otherwise.)" 11 66; then SMB1=1; else SMB1=0; fi
  if wt --yesno "Turn on the firewall (ufw) inside the container?\n\n(Recommended.)" 10 64; then SKIP_FIREWALL=0; else SKIP_FIREWALL=1; fi
  if wt --yesno "Install all updates (system and Paperless) automatically every night?\n\n(Recommended for a set-and-forget server.)" 11 66; then
    AUTO_UPDATES=1
    UPDATE_TIME=$(wt --inputbox "Time for the nightly updates (24-hour clock, e.g. 03:00)" 8 60 "$UPDATE_TIME") || cancelled
  else
    AUTO_UPDATES=0
  fi

  wt --yesno "Create the container with these settings?\n
  OS        : $var_os $var_version
  Container : $var_ctid
  Name      : $var_hostname
  CPU / RAM : $var_cpu cores / $var_ram MB (+ $var_swap MB swap)
  Disk      : $var_disk GB on $var_storage
  Network   : $var_bridge (DHCP)
  Login     : root, $([[ -n "$var_password" ]] && echo "with your password" || echo "no password (console opens directly)")
  Logins    : web $ADMIN_USER, share $SCAN_USER (passwords: $([[ -n "$ADMIN_PASSWORD$SCAN_PASSWORD" ]] && echo "yours / random if empty" || echo random))
  Languages : $OCR_LANGUAGE, SMB1: $( ((SMB1)) && echo on || echo off ), firewall: $( ((SKIP_FIREWALL)) && echo off || echo on )
  Updates   : $( ((AUTO_UPDATES)) && echo "every night at $UPDATE_TIME" || echo off )" 22 74 || cancelled
}

if (( SHOW_MENU )) && [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null; then
  settings_menu
fi

case "$var_os" in
  debian)
    var_version="${var_version:-13}"
    [[ "$var_version" == 13 || "$var_version" == 12 ]] || die "var_version=$var_version is not supported for Debian. Use 13 or 12."
    ;;
  ubuntu)
    var_version="${var_version:-26.04}"
    [[ "$var_version" == 26.04 || "$var_version" == 24.04 ]] || die "var_version=$var_version is not supported for Ubuntu. Use 26.04 or 24.04."
    ;;
  *) die "var_os=$var_os is not supported. Use debian or ubuntu." ;;
esac
TEMPLATE_PREFIX="${var_os}-${var_version}-standard"

[[ "$var_hostname" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] || die "var_hostname='$var_hostname' is not a valid host name."
for u in "$ADMIN_USER" "$SCAN_USER"; do
  [[ "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "User name '$u': use lower-case letters, digits, - and _ only."
done
for p in "$ADMIN_PASSWORD" "$SCAN_PASSWORD"; do
  [[ -z "$p" ]] || (( ${#p} >= 8 )) || die "Passwords need at least 8 characters."
done
[[ "$UPDATE_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "UPDATE_TIME='$UPDATE_TIME' is not a time like 03:00 (24-hour clock)."
for n in var_cpu var_ram var_swap var_disk; do
  [[ "${!n}" =~ ^[0-9]+$ ]] || die "$n must be a number (got '${!n}')."
done
(( var_ram >= 2048 )) || die "var_ram must be at least 2048 MB for Paperless-ngx."
(( var_disk >= 10 )) || die "var_disk must be at least 10 GB."
ip link show "$var_bridge" >/dev/null 2>&1 || die "Network bridge '$var_bridge' not found. Set var_bridge=..."
if [[ -n "${var_sshkey:-}" ]]; then
  [[ -r "$var_sshkey" ]] || die "var_sshkey file '$var_sshkey' not found."
fi
if [[ -n "$var_password" ]] && (( ${#var_password} < 5 )); then
  die "var_password must be at least 5 characters (Proxmox's minimum)."
fi

if [[ -z "${var_ctid:-}" ]]; then var_ctid=$(pvesh get /cluster/nextid); fi
[[ "$var_ctid" =~ ^[0-9]+$ ]] || die "var_ctid must be a number."
if pct status "$var_ctid" >/dev/null 2>&1 || qm status "$var_ctid" >/dev/null 2>&1; then
  die "ID $var_ctid is already in use. Set var_ctid=... to a free ID."
fi

active_storages() { pvesm status -content "$1" 2>/dev/null | awk 'NR > 1 && $3 == "active" {print $1}'; }
if [[ -z "${var_storage:-}" ]]; then
  if active_storages rootdir | grep -qx local-lvm; then var_storage=local-lvm
  else var_storage=$(active_storages rootdir | head -n 1); fi
fi
[[ -n "$var_storage" ]] || die "No storage for containers found. Set var_storage=..."
active_storages rootdir | grep -qx "$var_storage" || die "Storage '$var_storage' doesn't hold containers (or isn't active)."
if active_storages vztmpl | grep -qx local; then TEMPLATE_STORAGE=local
else TEMPLATE_STORAGE=$(active_storages vztmpl | head -n 1); fi
[[ -n "$TEMPLATE_STORAGE" ]] || die "No storage holds container templates. Enable 'Container template' on a storage (Datacenter > Storage)."

cat <<EOF

 Creating a Paperless-ngx container:
   Container : $var_ctid
   Name      : $var_hostname
   OS        : $var_os $var_version (Proxmox template), unprivileged, nesting and keyctl on
   CPU / RAM : $var_cpu cores / $var_ram MB (+ $var_swap MB swap)
   Disk      : $var_disk GB on $var_storage
   Network   : $var_bridge (DHCP)
   Login     : root, $([[ -n "$var_password" ]] && echo "with your var_password" || echo "automatic on the console")
   Options   : OCR_LANGUAGE=$OCR_LANGUAGE SMB1=$SMB1 SKIP_FIREWALL=$SKIP_FIREWALL
   Updates   : $( [[ "$AUTO_UPDATES" == 1 ]] && echo "all updates every night at $UPDATE_TIME" || echo off )
   Scripts   : $([[ -n "$SRC_DIR" ]] && echo "copied from $SRC_DIR" || echo "downloaded from $REPO_URL")
EOF

# ---------------------------------------------------------------------------
# 1. Container template
# ---------------------------------------------------------------------------
log "Finding the latest $TEMPLATE_PREFIX template"
pveam update >/dev/null || warn "Could not refresh the template list. Using the one Proxmox already has."
TEMPLATE=$(pveam available --section system | awk '{print $2}' \
  | grep -E "^${TEMPLATE_PREFIX}_.*_amd64\.tar\.(zst|xz|gz)$" | sort -V | tail -n 1 || true)
[[ -n "$TEMPLATE" ]] || die "No $TEMPLATE_PREFIX template is available from Proxmox."
if pveam list "$TEMPLATE_STORAGE" | awk '{print $1}' | grep -qx "$TEMPLATE_STORAGE:vztmpl/$TEMPLATE"; then
  echo "Using $TEMPLATE (already downloaded)."
else
  log "Downloading $TEMPLATE"
  pveam download "$TEMPLATE_STORAGE" "$TEMPLATE" || die "Could not download $TEMPLATE."
fi

# ---------------------------------------------------------------------------
# 2. Create and start the container
# ---------------------------------------------------------------------------
log "Creating container $var_ctid"
# shellcheck disable=SC2054  # the commas in nesting=1,keyctl=1 are intended
create_args=(
  --hostname "$var_hostname" --cores "$var_cpu" --memory "$var_ram" --swap "$var_swap"
  --rootfs "$var_storage:$var_disk"
  --net0 "name=eth0,bridge=$var_bridge,ip=dhcp"
  --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1
  --timezone host
  --description "Paperless-ngx with a scan share, created by paperless-easy-install (proxmox-lxc.sh)."
)
if [[ -n "$var_password" ]]; then
  create_args+=(--password "$var_password")
else
  create_args+=(--cmode shell)
fi
[[ -n "${var_sshkey:-}" ]] && create_args+=(--ssh-public-keys "$var_sshkey")
pct create "$var_ctid" "$TEMPLATE_STORAGE:vztmpl/$TEMPLATE" "${create_args[@]}" >/dev/null

log "Starting container $var_ctid"
pct start "$var_ctid"

in_ct() { pct exec "$var_ctid" -- env LANG=C.UTF-8 LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive "$@"; }

printf 'Waiting for the network'
for _ in $(seq 1 60); do
  if in_ct sh -c 'ip -4 route show default | grep -q . && getent hosts deb.debian.org >/dev/null' 2>/dev/null; then
    net_ok=1; break
  fi
  printf '.'; sleep 2
done
echo
[[ "${net_ok:-0}" == 1 ]] || die "Container $var_ctid has no network after 2 minutes. Check the bridge '$var_bridge' and DHCP."

# ---------------------------------------------------------------------------
# 3. Install Paperless-ngx inside the container
# ---------------------------------------------------------------------------
log "Copying the scripts into the container"
in_ct mkdir -p "$REPO_DIR"
if [[ -n "$SRC_DIR" ]]; then
  for f in "${REPO_FILES[@]}"; do
    [[ -f "$SRC_DIR/$f" ]] && pct push "$var_ctid" "$SRC_DIR/$f" "$REPO_DIR/$f"
  done
else
  in_ct bash -c "apt-get update -qq && apt-get install -y -qq git ca-certificates >/dev/null" \
    || die "Could not install git in the container."
  in_ct bash -c "rm -rf $REPO_DIR && git clone -q $REPO_URL $REPO_DIR" \
    || die "Could not download the scripts from $REPO_URL."
fi

log "Installing Paperless-ngx inside the container (about 5-15 minutes)"
in_ct env OCR_LANGUAGE="$OCR_LANGUAGE" SMB1="$SMB1" SKIP_FIREWALL="$SKIP_FIREWALL" \
  AUTO_UPDATES="$AUTO_UPDATES" UPDATE_TIME="$UPDATE_TIME" \
  ADMIN_USER="$ADMIN_USER" ADMIN_PASSWORD="$ADMIN_PASSWORD" SCAN_USER="$SCAN_USER" SCAN_PASSWORD="$SCAN_PASSWORD" \
  bash "$REPO_DIR/install-paperless.sh" \
  || die "The install failed. Fix the problem, then in the container's console run: bash $REPO_DIR/install-paperless.sh"

# ---------------------------------------------------------------------------
# 4. Console login (adapted from community-scripts' customize(), MIT)
# ---------------------------------------------------------------------------
if [[ -z "$var_password" ]]; then
  log "Turning on automatic root login on the Proxmox console"
  in_ct bash -s <<'EOS'
set -e
passwd -d root >/dev/null
opts='--autologin root --noissue --keep-baud'
if [ -f /usr/lib/systemd/system/container-getty@.service ] || [ -f /lib/systemd/system/container-getty@.service ]; then
  mkdir -p /etc/systemd/system/container-getty@.service.d
  cat > /etc/systemd/system/container-getty@.service.d/autologin.conf <<EOF
# Added by paperless-easy-install (proxmox-lxc.sh): log in as root automatically.
[Service]
Environment=TERM=linux
ExecStart=
ExecStart=-/sbin/agetty $opts - 115200,38400,9600 linux
EOF
fi
if [ -f /usr/lib/systemd/system/console-getty.service ] || [ -f /lib/systemd/system/console-getty.service ]; then
  port='-'; stdio=''
  if grep -qs '^StandardInput=null' /run/systemd/system/console-getty.service.d/override.conf; then
    port='console'; stdio='StandardInput=null
StandardOutput=null'
  fi
  mkdir -p /etc/systemd/system/console-getty.service.d
  cat > /etc/systemd/system/console-getty.service.d/autologin.conf <<EOF
# Added by paperless-easy-install (proxmox-lxc.sh): log in as root automatically.
[Service]
Environment=TERM=linux
ExecStart=
ExecStart=-/sbin/agetty $opts 115200,38400,9600 $port linux
$stdio
EOF
fi
systemctl daemon-reload
systemctl restart 'container-getty@*.service' 2>/dev/null || true
systemctl try-restart console-getty.service 2>/dev/null || true

sed -i '/^# >>> paperless-console/,/^# <<< paperless-console/d' /root/.bashrc
cat >> /root/.bashrc <<'EOF'
# >>> paperless-console (proxmox-lxc.sh): show the Paperless status when the Proxmox console opens
if [[ $- == *i* ]] && ! shopt -q login_shell && [ -z "${SSH_CONNECTION:-}${PAPERLESS_STATUS_SHOWN:-}" ] && [ -x /usr/local/bin/paperless-status ]; then
  export PAPERLESS_STATUS_SHOWN=1
  export HOME="${HOME:-/root}" USER="${USER:-root}" LOGNAME="${LOGNAME:-root}"
  export LANG="${LANG:-C.UTF-8}" TERM="${TERM:-linux}"
  cd "$HOME"
  printf '\033[3J\033[H\033[2J'
  /usr/local/bin/paperless-status
  clear() { command clear "$@"; /usr/local/bin/paperless-status; }
  bind -x '"\C-l": clear' 2>/dev/null
  # Proxmox keeps this shell between visits and reattaches it, which resizes the
  # terminal: redraw the status then. The prompt is redrawn only once bash has shown
  # one, or it would show twice.
  PROMPT_COMMAND="_paperless_prompted=1${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
  trap 'command clear; /usr/local/bin/paperless-status; [ -n "${_paperless_prompted:-}" ] && printf "%s" "${PS1@P}"' WINCH
fi
# <<< paperless-console
EOF
EOS
fi

# ---------------------------------------------------------------------------
# 5. Summary
# ---------------------------------------------------------------------------
cat <<EOF

========================================================================
 Paperless-ngx is installed in container $var_ctid ($var_hostname)

 The web address, the admin login and the scan share login are shown
 above, and saved in the container at /root/paperless-credentials.txt.
 To see them again, in the Proxmox host shell:
   pct exec $var_ctid -- cat /root/paperless-credentials.txt

 Console : container $var_ctid > Console $([[ -z "$var_password" ]] && echo "(no password)" || echo "(log in as root)")
 Next    : set up "scan to folder" on the printers, then load your
           client list: paperless-clients /root/clients.csv
           See README.md.
========================================================================
EOF
