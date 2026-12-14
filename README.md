# Paperless-ngx Easy Install for Debian / Ubuntu, sorted by printer serial number

A one-step install script for [Paperless-ngx](https://docs.paperless-ngx.com/) with a **scan share** for your printers, which **sorts scans by client automatically** using the printer serial number on each page.

> **Made for personal use.** I wrote this script for my own printer-service work and am sharing it as-is. It is not a commercial product, it comes with no support, and it is **not** made, endorsed or supported by the Paperless-ngx project. Read the [Disclaimer](#disclaimer) before you use it.

## What it does

[Paperless-ngx](https://docs.paperless-ngx.com/) is free, open-source document management software. It reads every document (OCR), makes it searchable and files it away.

This setup is made for a printer-service business. Printers scan their counter pages (meter reads) to **one shared folder**. Paperless reads each page, finds the printer's **serial number** and files the document under the **client** who owns that printer. It works the same for any brand or model, and nobody has to pick a folder or type a name at the printer.

```
Printer  --scan to folder (SMB)-->  \\SERVER\scans  -->  Paperless reads the page (OCR)
                                                         finds serial E78123456
                                                         -> client: Acme Corp
                                                         -> filed in Acme Corp/2026/...
```

- **Each client** is a *Correspondent* in Paperless, set to match the serial numbers of that client's printers. You keep the list in a spreadsheet and load it with one command.
- **Third-party repairs:** the client who hired you stays the correspondent, and the third party is added as a **tag**. Filter by either one, or both.
- **Reading mistakes are allowed for:** `0`/`O`, `1`/`I`/`L`, `5`/`S`, `8`/`B` and `2`/`Z` are treated as the same, so a serial read as `SNO025` still matches `SN0025`.
- **Anything without a known serial** keeps the **Inbox** tag and no client, so it's easy to find and sort by hand.

Setting this up by hand takes many steps: Docker, Paperless with its database, a Samba share, users and permissions, the firewall, and the matching rules for every client. **`install-paperless.sh` does all of them for you,** and also sets the server to install updates by itself every night, so it stays patched. It detects whether it's running on a normal machine or in an LXC container, and adjusts itself.

## How to install

Everything is in **[INSTALL.md](INSTALL.md)**.

**Quickest, on Proxmox:** this creates a new LXC container with Paperless-ngx and the scan share installed. Run it in the **Proxmox host shell**. A menu lets you use the defaults or choose the settings, including your own logins:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/syoong81/paperless-easy-install/main/proxmox-lxc.sh)"
```

Without a password, the container's Proxmox console opens straight to a root shell with the Paperless status, every time, like the Home Assistant OS console. See [INSTALL.md](INSTALL.md#quickest-a-new-proxmox-lxc-container-with-one-command).

**By hand,** on an existing Debian or Ubuntu VM or physical machine:

```bash
sudo apt-get update && sudo apt-get install -y git
```

```bash
git clone https://github.com/syoong81/paperless-easy-install.git ~/paperless-easy-install && sudo bash ~/paperless-easy-install/install-paperless.sh
```

In a Proxmox LXC container's console you're root, so leave out `sudo`. At the end, the script shows the web address (`http://SERVER-IP:8000`), the web login and the scan share login. `paperless-logins` shows them again or changes them. Then set up the printers and load your client list: see [INSTALL.md](INSTALL.md#contents).

## Supported systems

| System | Status |
|---|---|
| Debian 13 (trixie), new LXC container from the one-line `proxmox-lxc.sh` command on Proxmox VE 9.3, Paperless-ngx 3.6 | ✅ Tested from the public GitHub copy with no menu: install, Docker and Compose from Debian's packages, web and scan share logins (wrong passwords refused), scans uploaded through the share sorted by client, ufw firewall, nightly updates set up, console status screen without a password. Re-running the script also tested |
| Ubuntu 26.04 LTS, new LXC container from the one-line `proxmox-lxc.sh` command on Proxmox VE 9.3, Paperless-ngx 3.6 | ✅ Tested from the public GitHub copy with no menu: the same checks as Debian 13, all passed |
| Sorting by serial number | ✅ Tested with Ricoh-, Canon-, Kyocera- and HP-style test pages: each known serial went to its client, a third-party repair also got its tag, an unknown serial stayed in the Inbox with no client, and a serial read as `SNO…` instead of `SN0…` still matched |
| Client with 30 serial numbers | ✅ Tested: sorted through a Paperless workflow |
| `paperless-logins` | ✅ Tested: changing both logins; the old share login stops working; re-running the install keeps the changed logins |
| Debian 12, Ubuntu 24.04, and any of them on a VM or physical machine | Supported, not yet tested |

The test pages were made on a computer, not scanned on a printer, so check real scans first ([step 6](INSTALL.md#6-check-the-serial-number-reads-correctly)). The machine must be 64-bit Intel/AMD (x86_64) or ARM (aarch64).

## Files

| File | What it is |
|---|---|
| `install-paperless.sh` | The install script |
| `proxmox-lxc.sh` | Run on a Proxmox host: creates a new LXC container with everything installed, in one command |
| `import-clients.py` | Loads your client / serial number list into Paperless. On the server: `paperless-clients` |
| `paperless-logins.sh` | Shows or changes the web login and the scan share login (`paperless-logins`) |
| `paperless-status.sh` | The console status screen (`paperless-status`): what's running, the IP and the addresses |
| `clients.example.csv` | An example client list |
| `INSTALL.md` | Step-by-step install and setup guide |
| `LICENSE` | MIT License for these scripts and guides |

## License

The scripts and guides in this repository are released under the [MIT License](LICENSE). That license covers **only this repository**.

- **Paperless-ngx:** © the Paperless-ngx contributors, licensed under the [GNU GPL v3](https://github.com/paperless-ngx/paperless-ngx/blob/dev/LICENSE). This repository does **not** include or modify any Paperless-ngx code. The install script runs the unmodified official container image from `ghcr.io/paperless-ngx/paperless-ngx`. The guides here are written independently and copy none of the [Paperless-ngx documentation](https://docs.paperless-ngx.com/).
- **community-scripts:** the automatic console login in `proxmox-lxc.sh` is adapted from [community-scripts](https://github.com/community-scripts/core) (MIT License, © tteck and community-scripts ORG).
- **Other software the scripts install:** Docker, PostgreSQL, Redis, Samba, Debian/Ubuntu packages and container templates all come straight from their official sources, under their own licenses. This repository doesn't redistribute any of them.

---

## Disclaimer

**Please read this carefully. By using this script, you accept these terms.**

1. **Personal project.** This script was made for personal use and is shared in the hope that it is useful. There is no support, maintenance commitment or guarantee of future updates.

2. **No warranty.** This script and its instructions are provided **"AS IS"**, without warranty of any kind, express or implied. That includes, but is not limited to, warranties of merchantability, fitness for a particular purpose, and non-infringement.

3. **Limitation of liability.** To the maximum extent permitted by law, the author and contributors are **not liable** for any claim, damages or other liability arising from the use of, or inability to use, this script or Paperless-ngx. That covers, without limitation, data loss, downtime, security incidents, documents that are lost or filed under the wrong client, hardware damage, and lost profits. It applies whether the claim is in contract, tort or otherwise.

4. **Check the sorting.** Sorting depends on text recognition (OCR) reading a serial number correctly from a scan. It can fail or pick the wrong client, for example when a page shows more than one serial number. **Check important documents before you rely on the client they were filed under**, for example before billing.

5. **You are responsible for your system.** The script changes system configuration: it installs Docker and packages, creates user accounts, replaces the Samba configuration (keeping a copy), and (on a VM or physical machine) **turns on a firewall that blocks other incoming traffic**. Run it only on a machine you own or are authorized to administer. Ideally use a fresh, dedicated machine. **Back up anything important first.**

6. **Review before running.** The script runs with administrator (root) rights. Read it, or have someone you trust read it, before you run it. Test it on a non-production machine first.

7. **Security is your responsibility.** After installation, you must:
   - keep the logins safe, and change them if anyone who shouldn't know them does (`paperless-logins`),
   - keep the operating system and Paperless-ngx updated,
   - **never** expose Paperless or the scan share directly to the internet,
   - decide who may reach the server on your network.

8. **Privacy and data protection.** Paperless stores every scanned document and its text, which may include your clients' personal or confidential information. *You* are responsible for complying with the data-protection laws that apply to you (e.g. GDPR, HIPAA) and with your clients' agreements.

9. **Third-party software.** The script downloads software from Debian/Ubuntu package mirrors, Docker Hub and the GitHub container registry. Each is covered by its own license and terms. **Paperless-ngx is licensed under the [GNU GPL v3](https://github.com/paperless-ngx/paperless-ngx/blob/dev/LICENSE)**, and you must comply with it. The images are downloaded by name, without a checksum pinned by this script, so the script **cannot** guarantee that the software is free of defects or vulnerabilities.

10. **Not professional advice.** These instructions are general guidance, not legal, security or IT consulting advice.

11. **Trademarks.** Paperless-ngx, Docker, Debian, Ubuntu and Proxmox are trademarks of their respective owners. Printer brands are named only as examples. They are used here only to identify the software or hardware, with no affiliation implied.
