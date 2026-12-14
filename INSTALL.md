# Install guide

## Quickest: a new Proxmox LXC container with one command

If you use Proxmox, this one command creates a new **LXC container** with Paperless-ngx and the scan share already installed. Run it in the **Proxmox host shell**: click your **node** in the web UI, then **Shell**.

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

**It opens a menu,** like the community-scripts: choose **Use the default settings**, or **Choose the settings** to pick the operating system (Debian 13, the default, Debian 12, Ubuntu 26.04 or 24.04), the container ID, name, CPU, memory, swap, disk, storage, network bridge, the logins, the root password, the document language and the install options. It shows everything once more before it creates the container. Esc cancels without changing anything.

**Either way, it asks whether you want to choose the logins:** the **Paperless web login** and the **scan share login** the printers use. If you don't, they're `admin` and `scanner` with random passwords, shown at the end. You can change them any time later with [`paperless-logins`](#logins).

**Using the menu:**

| Key | Does |
|---|---|
| **↑ / ↓** | Move between choices |
| **Space** | Select an option in a list with `( )` circles, such as the operating system |
| **Enter** | Accept the screen and go to the next one. A box with a value already filled in keeps that value. |
| **Tab** | Move between the text box and the **Ok / Cancel** (or **Yes / No**) buttons |
| **Esc** | Cancel. Nothing is created. |

To change a filled-in value, delete it with **Backspace** and type the new one. Password boxes show nothing while you type, which is normal. Each password is asked twice.

With the default settings, it:

1. **Downloads the official Debian 13 container template** with Proxmox's own template tool (`pveam`), which checks the template's checksum.
2. **Creates the container:** next free ID, unprivileged, with the **nesting** and **keyctl** features Docker needs, 2 cores, 3 GB RAM, 1 GB swap, 32 GB disk (all scans are kept here), DHCP on `vmbr0`, starts with the host.
3. **Installs Paperless-ngx and the scan share** inside it with this repo's installer. You see the install as it runs. The first time, it downloads about 1 GB.
4. **Adds the status screen.** If you didn't set a root password, the Proxmox **Console** opens straight to a root shell showing the Paperless status, every time you open it.
5. **Prints the web address and both logins** when it's done, after about 5–15 minutes.

Then continue at [step 4: Log in](#4-log-in). Inside the container, the scripts are in `/root/paperless-easy-install/`, for re-runs.

**Settings without the menu.** Put them in front of `bash`, e.g. `var_disk=64 bash -c "$(curl …)"`. Any setting skips the menu:

| Setting | Default | What it changes |
|---|---|---|
| `var_os` | `debian` | `debian` or `ubuntu` |
| `var_version` | `13` | Debian `13` or `12`; Ubuntu `26.04` or `24.04` |
| `var_ctid` | next free ID | Container ID |
| `var_hostname` | `paperless` | Container name and hostname |
| `var_cpu` / `var_ram` / `var_swap` / `var_disk` | `2` / `3072` / `1024` / `32` | Cores, RAM and swap in MB, disk in GB |
| `var_storage` | `local-lvm`, or the first that fits | Storage for the container |
| `var_bridge` | `vmbr0` | Network bridge |
| `var_password` | none | Root password. **Without one, the console opens without a password.** |
| `var_sshkey` | none | A public key file to allow for SSH as root |
| `ADMIN_USER`, `ADMIN_PASSWORD` | `admin`, random | The Paperless web login |
| `SCAN_USER`, `SCAN_PASSWORD` | `scanner`, random | The scan share login for the printers |
| `OCR_LANGUAGE`, `SMB1`, `SKIP_FIREWALL`, `AUTO_UPDATES`, `UPDATE_TIME` | | Passed on to the installer. See [Install options](#install-options). |

For example, with your own logins and no menu:

```bash
ADMIN_USER=office ADMIN_PASSWORD='your password' SCAN_PASSWORD='Scan2026x' bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

### Logging in to the container

| Login | User | Password |
|---|---|---|
| **Proxmox console**, no `var_password` | `root` | None: it opens a root shell with the status screen |
| **Proxmox console**, with `var_password` | `root` | Your `var_password` |
| **SSH** | `root` | Only with a key (`var_sshkey`). Root password logins over SSH are off, Debian's default. |
| **Paperless web page** | `admin`, or the one you chose | Shown at the end of the install. `paperless-logins` shows it again. |
| **Scan share** (printers) | `scanner`, or the one you chose | Shown at the end of the install. `paperless-logins` shows it again. |

**How the passwordless console works.** The container's console is set to Proxmox's **shell** mode (*Options → Console mode*). When you open **Console**, Proxmox starts a root shell inside the container, and it shows the status screen first. Only people who can already log in to Proxmox can open that console. `pct console CTID` on the host logs root in automatically as well.

**Good to know:**

- Proxmox keeps that shell running between visits and reconnects you to it, so you see what you left there. The status screen is drawn again each time you come back. `clear` (or Ctrl+L) also shows it again, and **`exit`** starts a fresh shell.
- Show the status any time with `paperless-status`.
- **Changing the console mode only takes effect after the container restarts.** If you switch it in *Options → Console mode*, restart the container.
- To remove the container later: **Container → More → Remove**. That deletes all documents in it.

The rest of this guide is for installing **by hand**, on any VM, physical machine or LXC container, and for setting up the printers and the client list after either kind of install.

---

## Install by hand

- **VM or physical machine:** a Proxmox VM, VirtualBox, Hyper-V, or an old PC/server, with Debian 12/13 or Ubuntu 24.04/26.04.
- **Proxmox LXC container:** lighter than a VM. It needs the **nesting** and **keyctl** features for Docker (*Options → Features*).

> Read the [Disclaimer](README.md#disclaimer) first. By running the scripts, you accept it.

### How commands are shown

- **VM / physical machine:** you're logged in as your own user, so commands start with `sudo`.
- **LXC container:** you're typing in the container's **Console** in the Proxmox web UI, logged in as `root`. **Leave out `sudo`.**

Type or paste each command and press **Enter**. When you type a password, **nothing appears on screen**. That's normal.

## Contents

1. [Prepare the machine](#1-prepare-the-machine)
2. [Get the scripts](#2-get-the-scripts)
3. [Run the installer](#3-run-the-installer)
4. [Log in](#4-log-in)
5. [Set up "scan to folder" on the printers](#5-set-up-scan-to-folder-on-the-printers)
6. [Check the serial number reads correctly](#6-check-the-serial-number-reads-correctly)
7. [Load the client list](#7-load-the-client-list)

Reference: [Install options](#install-options) · [Logins](#logins) · [Clients with many printers](#clients-with-many-printers) · [Using it day to day](#using-it-day-to-day) · [Status screen](#status-screen) · [Automatic updates](#automatic-updates) · [Updating the scripts](#updating-the-scripts) · [What the script changes](#what-the-script-changes) · [Everyday commands](#everyday-commands) · [Backups](#backups) · [Security](#security) · [Troubleshooting](#troubleshooting) · [Uninstall](#uninstall)

---

## 1. Prepare the machine

### VM or physical machine

Install Debian 12/13 or Ubuntu 24.04/26.04, 64-bit. Give it at least **2 GB RAM** (3 GB or more is better, since reading scans uses memory) and enough disk for your documents: **32 GB** is a good start. Give it a **fixed IP address** (a DHCP reservation on your router is easiest), because the printers save to that address.

Update it first:

```bash
sudo apt-get update && sudo apt-get -y full-upgrade
```

### Proxmox LXC container

Create a container from the Debian 13 template with **Unprivileged** checked, at least **2 GB RAM**, **32 GB** disk and a network address. Before you start it, turn on **nesting** and **keyctl**: *Container → Options → Features*. Docker doesn't run without them. Then start it and open its **Console**.

## 2. Get the scripts

```bash
sudo apt-get update && sudo apt-get install -y git
```

```bash
git clone https://github.com/syoong81/paperless-easy-install.git ~/paperless-easy-install
```

## 3. Run the installer

```bash
sudo bash ~/paperless-easy-install/install-paperless.sh
```

To choose the logins right away, put them in front: `sudo ADMIN_USER=office ADMIN_PASSWORD='your password' SCAN_PASSWORD='Scan2026x' bash ~/paperless-easy-install/install-paperless.sh`. Other settings are in [Install options](#install-options).

It takes about 5–15 minutes. It installs Docker, downloads and starts Paperless-ngx with its database, sets up the scan share, the firewall and nightly updates, and adds the status screen. At the end it shows:

- the **web address**, `http://SERVER-IP:8000`,
- the **web login** (user and password),
- the **scan share** address, `\\SERVER-IP\scans`, and its login.

They're also saved in `/root/paperless-credentials.txt`, readable by root only. **Running the script again is safe:** it keeps the logins and all documents.

## 4. Log in

Open `http://SERVER-IP:8000` in a browser and log in with the web login. If you didn't choose your own logins, set them now, in the server's console:

```bash
sudo paperless-logins admin
```

```bash
sudo paperless-logins share
```

See [Logins](#logins).

## 5. Set up "scan to folder" on the printers

On each printer, add **one** SMB destination (often called *Scan to Folder*, *Scan to SMB* or *Scan to Network*):

| Field | Value |
|---|---|
| Host / server | the server's IP address |
| Share / path | `scans` (some printers want `\\SERVER-IP\scans` or `smb://SERVER-IP/scans`) |
| User | the share user (`scanner` unless you chose another one) |
| Password | the share password: `sudo paperless-logins` shows it |
| File type | **PDF** (searchable PDF is fine too) |

Every printer uses the same destination. You never add a folder per client. Paperless picks up each file within seconds and removes it from the share.

## 6. Check the serial number reads correctly

Before you load the whole client list, scan the counter page from **one printer of each brand** you service. Then, in Paperless:

1. Open the document.
2. Go to the **Content** tab. It shows the text Paperless read from the page.
3. Check that the **serial number is there and spelled correctly**.

Small reading mistakes are already allowed for. Text recognition often mixes up `0`/`O`, `1`/`I`/`L`, `5`/`S`, `8`/`B` and `2`/`Z`, and sometimes adds or drops a space, so `SN0025` also matches when it's read as `SNO025`. If a brand's serial number comes out wrong in some other way, note the brand and what it read, so the matching can be adjusted for it.

## 7. Load the client list

Make a spreadsheet with one row per printer and save it as **CSV** (see [clients.example.csv](clients.example.csv)):

| client | serial | third_party | model | notes |
|---|---|---|---|---|
| Acme Corp | E78123456 | | Ricoh IM C3000 | Front office |
| Acme Corp | XAB0042871 | | HP LaserJet M479 | |
| Smith Dental | CNB1R9K2TD | | Kyocera ECOSYS M3655 | |
| Acme Corp | VNB3K12345 | Riverside Clinic | Canon iR-ADV C5535 | Third-party repair |

- `client` and `serial` are required. A client with several printers has several rows.
- `third_party` is optional: who the repair was for, when a client hired you to work on someone else's printer. It becomes a tag.
- `model` and `notes` are for you. The script ignores them.
- Commas or semicolons both work, and so does a file saved from Excel.

**Load it on the server.** Copy the file to `/root/clients.csv`, or create it there with `nano /root/clients.csv`, then:

```bash
sudo paperless-clients /root/clients.csv --dry-run
```

That only shows what would change. To load it:

```bash
sudo paperless-clients /root/clients.csv
```

**Or from your PC** (needs Python 3). Get a token in Paperless: your name (top right) → **My Profile** → **API Auth Token**. Then, in the folder with `import-clients.py`:

```powershell
python import-clients.py clients.csv --url http://SERVER-IP:8000 --token YOUR-TOKEN
```

Run it again whenever the list changes, for example when you add a printer or a client. It updates what it made earlier and leaves everything else alone. It refuses a list where the same serial number is listed for two clients, or where two clients' serials would look the same to text recognition (such as `AB10` and `A81O`).

New scans are sorted from then on. To sort documents that were already in Paperless before you loaded the list:

```bash
sudo paperless-clients --retag
```

It never replaces a client that's already set on a document.

---

## Install options

Put them in front of `bash` when running `install-paperless.sh` (or `proxmox-lxc.sh`):

| Setting | Meaning |
|---|---|
| `OCR_LANGUAGE=eng` | Language(s) of your documents, e.g. `eng+deu` |
| `SMB1=1` | Allow old printers that only speak SMB1 (less secure) |
| `SKIP_FIREWALL=1` | Don't set up ufw (you handle the firewall yourself) |
| `AUTO_UPDATES=0` | Don't install updates every night |
| `UPDATE_TIME=03:00` | When the nightly updates run (24-hour clock, server time) |
| `PAPERLESS_TAG=latest` | Paperless-ngx image version |
| `ADMIN_USER=` `ADMIN_PASSWORD=` | The Paperless web login (default: `admin`, random password) |
| `SCAN_USER=` `SCAN_PASSWORD=` | The scan share login (default: `scanner`, random password) |

## Logins

```bash
sudo paperless-logins
```

Shows both logins, with their passwords.

```bash
sudo paperless-logins admin
```

Changes the Paperless web login: it asks for a user name and a password. Leave an answer empty to keep what's there.

```bash
sudo paperless-logins share
```

Changes the scan share login the printers use. Afterwards, **update it on each printer**: the old share login stops working.

- Passwords need at least 8 characters. For the share, letters and digits are safest, because some printers don't accept symbols or spaces.
- They can also be given without questions: `paperless-logins share --password Scan2026x`.
- From the Proxmox host shell: `pct exec CTID -- paperless-logins`.
- When you change the web login's **user name**, the old user stays in Paperless. Remove it there under *Settings → Users & Groups* if you don't need it.
- A password you change in the Paperless web page works too, but `paperless-logins` then shows the old one. Use `paperless-logins admin` to keep them in step.

## Clients with many printers

Paperless allows 256 characters in a client's match list, which is about 10 serial numbers once reading mistakes are allowed for. For a client with more, `paperless-clients` turns matching off on the client itself and creates a Paperless **workflow** named `Serials: client NAME` that matches all of them. New scans are sorted the same way, and the workflows are listed under *Manage → Workflows*.

One difference: `paperless-clients --retag` doesn't run these workflows. Documents for such a client that were in Paperless before you loaded the list have to be set by hand: select them in the document list, then set the **Correspondent** for all of them at once.

## Using it day to day

- **Everything for one client:** Documents → filter **Correspondent**.
- **Everything for a third party:** filter **Tags**.
- **Documents that weren't recognised:** Documents → Correspondent: *Not assigned*. Open one, check the **Content** tab for the serial number, then either fix the list or set the client by hand.
- **Mark as checked:** remove the **Inbox** tag.
- **On disk,** files are kept in a folder per client: `/opt/paperless/media/documents/originals/CLIENT/YEAR/`. Documents without a client are in a folder named `none`, and move to the client's folder once one is set.

## Status screen

`paperless-status` shows what's running, the IP address, the Paperless version, the web address and the scan share:

```
 Paperless-ngx Document Server 3.6.0
 Debian GNU/Linux 13
 ----------------------------------------------------------------
 Paperless     : running              Database : running
 Scan share    : running              Firewall : on
 Name          : paperless            IP       : 192.168.1.50

 Web page      : http://192.168.1.50:8000   (user: admin)
 Scan share    : \\192.168.1.50\scans   (user: scanner)
                 smb://192.168.1.50/scans
 ----------------------------------------------------------------
```

On a VM or physical machine, it shows above the console's login prompt and refreshes every minute, so it follows the server to a new network. It also shows after logging in (not over SSH), and on the Proxmox container console. To remove it: `sudo bash ~/paperless-easy-install/paperless-status.sh --remove`.

## Automatic updates

On by default. Every night:

- **Paperless-ngx** (and its database and Redis images) is updated 30 minutes before `UPDATE_TIME`: new images are downloaded and the containers restarted.
- **All system updates** are installed at `UPDATE_TIME` (03:00 by default, server time) with `unattended-upgrades`. The server restarts only when an update needs it.

PostgreSQL stays on major version 17: a new major version needs a manual database upgrade. To turn the updates off, run the install again with `AUTO_UPDATES=0`.

## Updating the scripts

```bash
cd ~/paperless-easy-install && git pull
```

```bash
sudo bash ~/paperless-easy-install/install-paperless.sh
```

Re-running the install keeps the logins and all documents.

## What the script changes

| What | Where |
|---|---|
| Docker and Docker Compose | Debian/Ubuntu packages (on Debian 12: Docker's own repository, for Compose v2) |
| Paperless-ngx, PostgreSQL 17, Redis | `/opt/paperless`: `docker-compose.yml`, settings (`paperless.env`, `db.env`), documents, database |
| Passwords | `/opt/paperless/.secrets` and `/root/paperless-credentials.txt` (root only) |
| Users | `scanner` (owns the scans; no login, no shell), plus the share user if you chose another one |
| Scan share | `/etc/samba/smb.conf` (the old one is kept as `smb.conf.before-paperless`) |
| Commands | `/usr/local/bin/paperless-clients`, `paperless-logins`, `paperless-status` |
| Status screen | `paperless-status.{service,timer}`, `/etc/issue.d/50-paperless.issue`, `/etc/profile.d/zz-paperless-status.sh` |
| Nightly updates | `/etc/apt/apt.conf.d/52paperless-auto-updates`, times for `apt-daily*.timer`, `paperless-update.{service,timer}` |
| Firewall | ufw: SSH (22), scan share (445), Paperless (8000) open; everything else in blocked |

## Everyday commands

| Command | Does |
|---|---|
| `paperless-status` | Shows what's running and the addresses |
| `sudo paperless-logins` | Shows the logins; `admin` / `share` change them |
| `sudo paperless-clients /root/clients.csv` | Loads the client list; `--dry-run` only shows the changes |
| `sudo paperless-clients --retag` | Sorts documents already in Paperless again |
| `cd /opt/paperless && sudo docker compose logs -f webserver` | Paperless's log |
| `cd /opt/paperless && sudo docker compose restart` | Restarts Paperless |

## Backups

Everything is in **`/opt/paperless`**: documents, the database and settings. On Proxmox, back up the whole container (*Datacenter → Backup*). Paperless also has its own export, which you can copy elsewhere:

```bash
cd /opt/paperless && sudo docker compose exec webserver document_exporter ../export
```

The export lands in `/opt/paperless/export`.

## Security

- Keep Paperless and the scan share **on your local network**. Never forward ports 8000 or 445 to the internet. For access from outside, use a VPN (such as Tailscale or WireGuard).
- Anyone with the share login can save files into Paperless, so keep it to the printers.
- Change the logins if someone who shouldn't know them does: `paperless-logins`.
- Docker opens port 8000 itself, so it stays reachable even if you remove its ufw rule. To limit who can reach it, use the Proxmox firewall or your router.

## Troubleshooting

| Problem | What to do |
|---|---|
| The printer can't connect to the share | Check the IP, and the share user and password (`paperless-logins` shows them). Old printers may only speak SMB1: run the install again with `SMB1=1`. |
| You can't log in to Paperless | `sudo paperless-logins` shows the login. Or set a new password: `sudo paperless-logins admin`. |
| Files stay in the share | Paperless rejected them. See *File Tasks* in Paperless. Usually it's an unsupported file type: scan as PDF. |
| A document has the wrong client | The serial number may be listed under two clients, or the page shows another printer's serial too. Check the **Content** tab. |
| A document has no client | Its serial isn't in the list, or it was read wrongly: check the **Content** tab. |
| Paperless doesn't open | `cd /opt/paperless && sudo docker compose ps`, then `sudo docker compose logs webserver` |
| Docker won't start in an LXC container | Turn on **nesting** and **keyctl** (*Options → Features*), restart the container, and run the install again. |

## Uninstall

**Proxmox container:** *Container → More → Remove*. This deletes everything in it, including all documents.

**VM or physical machine:** back up `/opt/paperless` first if you want to keep the documents. Then:

```bash
cd /opt/paperless && sudo docker compose down && cd / && sudo rm -rf /opt/paperless
```

```bash
sudo bash ~/paperless-easy-install/paperless-status.sh --remove; sudo rm -f /usr/local/bin/paperless-clients /usr/local/bin/paperless-logins /root/paperless-credentials.txt
```

To put the old Samba configuration back: `sudo mv /etc/samba/smb.conf.before-paperless /etc/samba/smb.conf`.
