# Paperless-ngx Easy Install, sorted by printer serial number

Install scripts for [Paperless-ngx](https://docs.paperless-ngx.com/) with a **scan share** for your printers. Scans are **sorted by client automatically**, using the printer serial number on each page.

Made for a printer-service business. Printers scan their counter pages (meter reads) to one shared folder. Paperless reads every page, finds the printer's serial number and files the document under the client who owns that printer. It works the same for any brand or model, and nobody has to pick a folder or type a name at the printer.

> **Made for personal use**, shared as-is, with no support. Not made, endorsed or supported by the Paperless-ngx project.

## How it works

```
Printer  --scan to folder (SMB)-->  \\SERVER\scans  -->  Paperless reads the page (OCR)
                                                         finds serial E78123456
                                                         -> client: Acme Corp
                                                         -> filed in Acme Corp/2026/...
```

- **Each client** is a *Correspondent* in Paperless, set to match the serial numbers of that client's printers.
- **Third-party repairs**: the client who hired you stays the correspondent, and the third party is added as a **tag**. Filter by either one, or both.
- **Anything without a known serial** keeps the **Inbox** tag and no correspondent, so it's easy to find and sort by hand.
- On disk, files are kept in a folder per client: `/opt/paperless/media/documents/originals/CLIENT/YEAR/`.

## 1. Install

### On Proxmox: a new LXC container, in one command

In the **Proxmox host shell** (Node > Shell):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

A menu lets you use the defaults or choose them, and asks whether you want to **choose the logins** (the Paperless web login and the scan share login). The defaults are Debian 13, 2 cores, 3 GB RAM, a 32 GB disk, DHCP, the firewall on, and updates every night at 03:00. The container gets the `nesting` and `keyctl` features that Docker needs.

The settings can also go in front of the command, which skips the menu:

```bash
var_disk=64 var_ram=4096 bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

### By hand, on any Debian 12/13 or Ubuntu 24.04/26.04 machine or VM

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/syoong81/paperless-easy-install.git ~/paperless-easy-install
sudo bash ~/paperless-easy-install/install-paperless.sh
```

At the end it shows the **web address**, the **web login** and the **scan share login**. They're saved in `/root/paperless-credentials.txt`. Run `paperless-status` at any time to see the address and what's running.

### Logins

Unless you choose them, the web login is user `admin` and the share login is user `scanner`, each with a random password. To see or change them, in the container's console (or the server's shell, as root):

```bash
paperless-logins            # shows both logins, with their passwords
paperless-logins admin      # change the Paperless web login: asks for a user name and password
paperless-logins share      # change the scan share login the printers use
```

Leave an answer empty to keep what's there. After changing the share login, update it on each printer. From the Proxmox host shell, the same works with `pct exec CTID -- paperless-logins`.

You can also choose them when installing, which skips the questions:

```bash
ADMIN_USER=sheng ADMIN_PASSWORD='your password' SCAN_USER=scanner SCAN_PASSWORD='Scan2026x' bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

Passwords need at least 8 characters. For the share, letters and digits are safest, because some printers don't accept symbols or spaces.

| Setting | Meaning |
|---|---|
| `OCR_LANGUAGE=eng` | Language(s) of your documents, e.g. `eng+deu` |
| `SMB1=1` | Allow old printers that only speak SMB1 (less secure) |
| `SKIP_FIREWALL=1` | Don't set up ufw |
| `AUTO_UPDATES=0` | Don't install updates every night |
| `UPDATE_TIME=03:00` | When the nightly updates run |
| `ADMIN_USER=` `ADMIN_PASSWORD=` | The Paperless web login (default: `admin`, random password) |
| `SCAN_USER=` `SCAN_PASSWORD=` | The scan share login (default: `scanner`, random password) |

Running the install script again is safe. It keeps the passwords and all documents.

## 2. Set up "scan to folder" on the printers

On each printer, add **one** SMB destination (often called *Scan to Folder*, *Scan to SMB* or *Scan to Network*):

| Field | Value |
|---|---|
| Host / server | the server's IP address |
| Share / path | `scans` (some printers want `\\IP\scans` or `smb://IP/scans`) |
| User | the share user (`scanner` unless you chose another one) |
| Password | the share password: run `paperless-logins` to see it |
| File type | **PDF** (searchable PDF is fine too) |

Every printer uses the same destination. You never add a folder per client.

## 3. Check the serial number reads correctly (do this first)

Before you load the whole client list, scan the counter page from **one printer of each brand** you service. Then, in Paperless:

1. Open the document.
2. Go to the **Content** tab. It shows the text Paperless read from the page.
3. Check that the **serial number is there and spelled correctly**.

Small reading mistakes are already allowed for. Text recognition often mixes up `0`/`O`, `1`/`I`/`L`, `5`/`S`, `8`/`B` and `2`/`Z`, and sometimes adds or drops a space, so `SN0025` also matches when it's read as `SNO025`. If a brand's serial number comes out wrong in some other way, make a note of the brand and what it read, so the matching can be adjusted for it.

## 4. Load the client list

Make a spreadsheet with one row per printer and save it as **CSV** (see [clients.example.csv](clients.example.csv)):

| client | serial | third_party | model | notes |
|---|---|---|---|---|
| Acme Corp | E78123456 | | Ricoh IM C3000 | Front office |
| Acme Corp | XAB0042871 | | HP LaserJet M479 | |
| Smith Dental | CNB1R9K2TD | | Kyocera ECOSYS M3655 | |
| Acme Corp | VNB3K12345 | Riverside Clinic | Canon iR-ADV C5535 | Third-party repair |

- `client` and `serial` are required. A client with several printers has several rows.
- `third_party` is optional: who the repair was for, when a client hired you to work on someone else's printer.
- `model` and `notes` are for you. The script ignores them.
- Commas or semicolons both work, and so does a file saved from Excel.

**Load it from the server** (copy the file to `/root/clients.csv` first, or create it there with `nano /root/clients.csv`):

```bash
paperless-clients /root/clients.csv --dry-run   # only shows what would change
paperless-clients /root/clients.csv
```

**Or from your PC** (needs Python 3). Get a token in Paperless: your name (top right) > **My Profile** > **API Auth Token**.

```powershell
python import-clients.py clients.csv --url http://SERVER-IP:8000 --token YOUR-TOKEN
```

Run it again whenever the list changes, for example when you add a printer or a client. It updates what it made earlier and leaves everything else alone. It also refuses a list where the same serial number belongs to two clients.

New scans are sorted from then on. To sort documents that were already in Paperless before you loaded the list, run this on the server:

```bash
paperless-clients --retag
```

### Clients with many printers

Paperless allows 256 characters in a client's match list, which is about 10 serial numbers once reading mistakes are allowed for. For a client with more, the script turns matching off on the client itself and creates a Paperless **workflow** named `Serials: client NAME` that matches all of them. New scans are sorted the same way, and the workflows are listed under **Manage > Workflows**.

One difference: `paperless-clients --retag` doesn't run these workflows. Documents for such a client that were already in Paperless before you loaded the list have to be set by hand. Select them in the document list, then set the **Correspondent** for all of them at once.

The script also refuses two serial numbers for different clients that would look the same to text recognition, such as `AB10` and `A81O`.

## Using it day to day

- **Everything for one client**: Documents > filter **Correspondent**.
- **Everything for a third party**: filter **Tags**.
- **Documents that weren't recognised**: Documents > Correspondent: *Not assigned*. Open one, check the **Content** tab for the serial number, then either fix the list or set the client by hand. On disk they're kept in a folder named `none` until a client is set, and then they move to that client's folder.
- **Mark as checked**: remove the **Inbox** tag.

## Troubleshooting

| Problem | What to do |
|---|---|
| The printer can't connect to the share | Check the IP, and the share user and password (`paperless-logins` shows them). Old printers may only speak SMB1: run `SMB1=1 bash install-paperless.sh` again. |
| Files stay in the share | Paperless rejected them. See **File Tasks** in Paperless. Usually it's an unsupported file type: scan as PDF. |
| A document has the wrong client | The serial number is probably listed under two clients, or the page shows another printer's serial too. Check the **Content** tab. |
| Paperless doesn't open | `cd /opt/paperless && docker compose ps`, then `docker compose logs webserver` |

## Backups

Everything is in **`/opt/paperless`**: documents, the database and settings. On Proxmox, back up the whole container (Datacenter > Backup). Paperless also has its own export: `cd /opt/paperless && docker compose exec webserver document_exporter ../export`.

## Files

| File | What it is |
|---|---|
| `proxmox-lxc.sh` | Run on a Proxmox host: creates a container with everything installed |
| `install-paperless.sh` | Installs Docker, Paperless-ngx, the scan share, the firewall and nightly updates |
| `import-clients.py` | Loads the client / serial number list into Paperless (also run as `paperless-clients`) |
| `paperless-status.sh` | The status screen (`paperless-status`) |
| `paperless-logins.sh` | Shows or changes the web and share logins (`paperless-logins`) |
| `clients.example.csv` | An example client list |

## Status

| What | Result |
|---|---|
| Install in a Debian 13 LXC container on Proxmox VE 9.3 (Paperless-ngx API version 10) | ✅ Docker and Compose from Debian's packages, Paperless, the scan share, ufw and nightly updates set up on the first run |
| Scan share | ✅ Files saved over SMB are picked up and removed from the share. A wrong password is refused. |
| Sorting by serial number | ✅ Ricoh-, Canon-, Kyocera- and HP-style test pages: each known serial went to its client, a third-party repair also got its third-party tag, and an unknown serial stayed unassigned with the Inbox tag |
| Reading mistakes | ✅ A serial read as `SNO000000026` instead of `SN0000000026` still matched |
| Client with 30 serial numbers | ✅ Sorted through the workflow |
| `paperless-clients`, run again, and `--retag` | ✅ |
| `paperless-logins` | ✅ Changing both logins (including a password with spaces and symbols); the old share login stops working; running the install again keeps the changed logins |

The test pages were made on a computer, not scanned on a printer, so real scans should still be checked (step 3).

## License

MIT, see [LICENSE](LICENSE). This covers only the scripts in this repository. Paperless-ngx is licensed under GPL-3.0.
