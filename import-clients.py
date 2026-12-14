#!/usr/bin/env python3
"""Load a list of clients and their printer serial numbers into Paperless-ngx.

Each client becomes a Correspondent in Paperless, set to match the serial numbers
of that client's printers. When a scanned counter page (or any document) shows one
of those serial numbers, Paperless assigns the client by itself. A third party
(for third-party repairs) becomes a tag, matched the same way.

The list is a CSV file (Excel: File > Save As > CSV):

    client,serial,third_party,model,notes
    Acme Corp,E78123456,,Ricoh IM C3000,Front office
    Acme Corp,VNB3K12345,Riverside Clinic,Canon iR-ADV C5535,Third-party repair

Only 'client' and 'serial' are required. Run it again whenever the list changes:
it updates the clients and tags it made, and changes nothing else.

Usage:
    python3 import-clients.py clients.csv --url http://SERVER:8000 --token TOKEN
    python3 import-clients.py clients.csv --dry-run ...

The token is in Paperless: your name (top right) > My Profile > API Auth Token.
PAPERLESS_URL and PAPERLESS_TOKEN can be set instead of --url and --token.
On the server, 'paperless-clients clients.csv' fills both in for you.

Uses only Python's standard library (Python 3.8 or later).
"""

import argparse
import csv
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

# Paperless's matching algorithms (documents/models.py, MatchingModel).
MATCH_NONE = 0
MATCH_ANY = 1
MATCH_REGEX = 4
MATCH_MAX = 256  # max length of a 'match' field in Paperless

# Characters that text recognition (OCR) often mixes up. A serial number matches
# when it's read with any of these swapped, e.g. SN0025 also matches SNO025.
LOOKALIKES = ["0O", "1IL", "5S", "8B", "2Z"]
_CLASS = {ch: grp for grp in LOOKALIKES for ch in grp}

# Workflow constants (documents/models.py), used only for clients with too many
# serial numbers to fit in one match field.
TRIGGER_DOCUMENT_ADDED = 2
ACTION_ASSIGNMENT = 1
WORKFLOW_PREFIX = "Serials: "  # workflows this script made, recognised by this name

CLIENT_COLS = ("client", "customer", "correspondent")
SERIAL_COLS = ("serial", "serial number", "serial_number", "sn", "s/n")
THIRD_COLS = ("third_party", "third party", "thirdparty", "end customer", "end_customer")


class ListError(Exception):
    pass


# ---------------------------------------------------------------------------
# Reading the list
# ---------------------------------------------------------------------------
def read_rows(path):
    """Read the CSV file as a list of dicts with lower-case column names."""
    for encoding in ("utf-8-sig", "cp1252"):
        try:
            with open(path, newline="", encoding=encoding) as f:
                sample = f.read(4096)
                f.seek(0)
                try:
                    dialect = csv.Sniffer().sniff(sample, delimiters=",;\t")
                except csv.Error:
                    dialect = csv.excel
                reader = csv.reader(f, dialect)
                rows = list(reader)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise ListError(f"Cannot read {path}: save it as CSV (UTF-8).")
    if not rows:
        raise ListError(f"{path} is empty.")
    header = [h.strip().lower() for h in rows[0]]
    return header, rows[1:]


def find_col(header, names, required, what):
    for i, h in enumerate(header):
        if h in names:
            return i
    if required:
        raise ListError(
            f"The list has no '{what}' column. The first row should name the columns, "
            f"e.g.: client,serial,third_party"
        )
    return None


def clean(value):
    return " ".join(value.split())


def parse_list(path):
    """Return ({client: [serials]}, {third_party: [serials]}) from the CSV file."""
    header, rows = read_rows(path)
    c_col = find_col(header, CLIENT_COLS, True, "client")
    s_col = find_col(header, SERIAL_COLS, True, "serial")
    t_col = find_col(header, THIRD_COLS, False, "third_party")

    clients, third, seen = {}, {}, {}
    problems = []
    names = {}  # lower-case name -> spelling used first, so "ACME" and "Acme" are one client
    for n, row in enumerate(rows, start=2):
        if not any(cell.strip() for cell in row):
            continue
        get = lambda i: clean(row[i]) if i is not None and i < len(row) else ""
        client, serial, party = get(c_col), get(s_col), get(t_col)
        if not client or not serial:
            problems.append(f"row {n}: needs both a client and a serial number")
            continue
        if '"' in serial:
            problems.append(f"row {n}: a serial number can't contain a \" character")
            continue
        key = lookalike_key(serial)
        if key in seen and seen[key][1].lower() != client.lower():
            other = seen[key]
            same = "is also listed" if other[2].upper() == serial.upper() else \
                f"looks the same to text recognition as {other[2]}, listed"
            problems.append(f"row {n}: serial {serial} {same} for {other[1]} (row {other[0]})")
            continue
        seen.setdefault(key, (n, client, serial))
        client = names.setdefault(client.lower(), client)
        clients.setdefault(client, [])
        if serial not in clients[client]:
            clients[client].append(serial)
        if party:
            party = names.setdefault("3p:" + party.lower(), party)
            third.setdefault(party, [])
            if serial not in third[party]:
                third[party].append(serial)
    if problems:
        raise ListError("Please fix these rows in the list:\n  " + "\n  ".join(problems))
    if not clients:
        raise ListError("The list has no clients.")
    return clients, third


def lookalike_key(serial):
    """The serial as text recognition might see it: look-alike characters made equal."""
    return "".join(_CLASS.get(c, c)[0] for c in serial.upper() if not c.isspace())


def serial_pattern(serial):
    """A regex for one serial that allows look-alike characters and missing or extra
    spaces, e.g. SN0025 -> SN[0O]{2}[2Z][5S]."""
    tokens = []
    for c in serial.upper():
        if c.isspace():
            tok = r"\s*"
        elif c in _CLASS:
            tok = f"[{_CLASS[c]}]"
        else:
            tok = re.escape(c)
        if tokens and tokens[-1][0] == tok and tok != r"\s*":
            tokens[-1][1] += 1
        else:
            tokens.append([tok, 1])
    return "".join(t if n == 1 else (f"{t}{{{n}}}" if n > 2 or len(t) > 1 else t * n)
                   for t, n in tokens)


def chunk_patterns(serials, limit=MATCH_MAX):
    """Regexes of at most `limit` characters that together match all the serials."""
    wrap = lambda parts: r"\b(?:" + "|".join(parts) + r")\b"
    chunks, current = [], []
    for s in serials:
        p = serial_pattern(s)
        if len(wrap([p])) > limit:
            raise ListError(f"Serial number too long: {s}")
        if current and len(wrap(current + [p])) > limit:
            chunks.append(wrap(current))
            current = []
        current.append(p)
    if current:
        chunks.append(wrap(current))
    return chunks


# ---------------------------------------------------------------------------
# Paperless API
# ---------------------------------------------------------------------------
class Paperless:
    def __init__(self, url, token, dry_run=False):
        self.base = url.rstrip("/")
        self.token = token
        self.dry_run = dry_run
        self.version = None

    def request(self, method, path, data=None):
        url = path if path.startswith("http") else f"{self.base}/api/{path.lstrip('/')}"
        body = json.dumps(data).encode() if data is not None else None
        accept = "application/json"
        if self.version:
            accept += f"; version={self.version}"
        req = urllib.request.Request(url, data=body, method=method)
        req.add_header("Authorization", f"Token {self.token}")
        req.add_header("Accept", accept)
        if body is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                if self.version is None:
                    self.version = resp.headers.get("X-Api-Version")
                raw = resp.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")[:500]
            if e.code in (401, 403):
                raise ListError(
                    "Paperless refused the token. Copy it again from Paperless: "
                    "your name (top right) > My Profile > API Auth Token."
                )
            raise ListError(f"Paperless answered {e.code} to {method} {url}: {detail}")
        except urllib.error.URLError as e:
            raise ListError(f"Cannot reach Paperless at {self.base}: {e.reason}")

    def all(self, kind):
        items, url = [], f"{kind}/?page_size=100000"
        while url:
            page = self.request("GET", url)
            items.extend(page.get("results", []))
            url = page.get("next")
        return items

    def write(self, method, path, data, what):
        print(f"  {what}")
        if self.dry_run:
            return {"id": None, **(data or {})}
        return self.request(method, path, data)


# ---------------------------------------------------------------------------
# Applying the list
# ---------------------------------------------------------------------------
def apply(api, clients, third):
    # The first request also learns the API version (newer Paperless versions
    # redirect a bare /api/ to a web page, so don't start there).
    existing = {
        "correspondents": {c["name"].lower(): c for c in api.all("correspondents")},
        "tags": {t["name"].lower(): t for t in api.all("tags")},
    }
    workflows = {w["name"]: w for w in api.all("workflows")}
    wanted_workflows = set()
    counts = {"new": 0, "updated": 0, "same": 0}

    def ensure(kind, name, serials, label):
        """Create or update a correspondent or tag that matches these serials."""
        chunks = chunk_patterns(serials)
        if len(chunks) == 1:
            fields = {"match": chunks[0], "matching_algorithm": MATCH_REGEX, "is_insensitive": True}
        else:
            # Too many serials for one match field: a workflow does the matching instead.
            fields = {"match": "", "matching_algorithm": MATCH_NONE, "is_insensitive": True}
        obj = existing[kind].get(name.lower())
        if obj is None:
            obj = api.write("POST", f"{kind}/", {"name": name, **fields},
                            f"new {label}: {name} ({len(serials)} serial(s))")
            counts["new"] += 1
        elif any(obj.get(k) != v for k, v in fields.items()):
            obj = api.write("PATCH", f"{kind}/{obj['id']}/", fields,
                            f"updated {label}: {name} ({len(serials)} serial(s))")
            counts["updated"] += 1
        else:
            counts["same"] += 1
        if len(chunks) > 1:
            workflow_for(kind, name, obj, chunks, label)
        return obj

    def workflow_for(kind, name, obj, chunks, label):
        wf_name = f"{WORKFLOW_PREFIX}{label} {name}"
        wanted_workflows.add(wf_name)
        action = {"type": ACTION_ASSIGNMENT}
        if kind == "correspondents":
            action["assign_correspondent"] = obj["id"]
        else:
            action["assign_tags"] = [obj["id"]]
        triggers = [
            {"type": TRIGGER_DOCUMENT_ADDED, "matching_algorithm": MATCH_REGEX,
             "match": c, "is_insensitive": True}
            for c in chunks
        ]
        body = {"name": wf_name, "order": 100, "enabled": True,
                "triggers": triggers, "actions": [action]}
        old = workflows.get(wf_name)
        if old:
            old_matches = sorted(t.get("match", "") for t in old.get("triggers", []))
            if old_matches == sorted(chunks):
                return
            # Replace it: simpler and safer than editing nested triggers in place.
            api.write("DELETE", f"workflows/{old['id']}/", None, f"replacing workflow: {wf_name}")
        api.write("POST", "workflows/", body,
                  f"workflow: {wf_name} ({len(chunks)} serial groups, too many for one match field)")

    print("Clients:")
    for name in sorted(clients, key=str.lower):
        ensure("correspondents", name, clients[name], "client")
    if third:
        print("Third parties:")
        for name in sorted(third, key=str.lower):
            ensure("tags", name, third[name], "third party")

    # Workflows this script made earlier that are no longer needed.
    for wf_name, wf in workflows.items():
        if wf_name.startswith(WORKFLOW_PREFIX) and wf_name not in wanted_workflows:
            api.write("DELETE", f"workflows/{wf['id']}/", None, f"removed workflow: {wf_name}")

    # New documents get this tag until someone has checked them.
    if not any(t.get("is_inbox_tag") for t in existing["tags"].values()):
        inbox = existing["tags"].get("inbox")
        if inbox:
            api.write("PATCH", f"tags/{inbox['id']}/", {"is_inbox_tag": True},
                      "tag Inbox: now the inbox tag (new documents get it until they're checked)")
        else:
            api.write("POST", "tags/", {"name": "Inbox", "is_inbox_tag": True,
                                        "matching_algorithm": MATCH_NONE},
                      "new tag: Inbox (new documents get it until they're checked)")

    # A client left out of the list keeps its old serials: warn if they overlap.
    listed = {n.lower() for n in clients}
    all_serials = sorted({s for ss in clients.values() for s in ss})
    for c in existing["correspondents"].values():
        if c["name"].lower() in listed or not c.get("match"):
            continue
        if c.get("matching_algorithm") == MATCH_ANY:
            old = {t.strip('"').upper() for t in c["match"].split()}
            overlap = [s for s in all_serials if s.upper() in old]
        elif c.get("matching_algorithm") == MATCH_REGEX:
            try:
                rx = re.compile(c["match"], re.IGNORECASE)
            except re.error:
                continue
            overlap = [s for s in all_serials if rx.search(s)]
        else:
            continue
        if overlap:
            print(f"  [!] {c['name']} is not in the list but still matches {', '.join(overlap)}. "
                  f"Remove those in Paperless (Correspondents > {c['name']} > Match).")

    print(f"\n{counts['new']} new, {counts['updated']} updated, {counts['same']} unchanged"
          + (" (dry run: nothing was changed)" if api.dry_run else "."))


def main():
    p = argparse.ArgumentParser(
        description="Load clients and printer serial numbers into Paperless-ngx.")
    p.add_argument("csv", help="the client list (CSV): client,serial[,third_party,...]")
    p.add_argument("--url", default=os.environ.get("PAPERLESS_URL"),
                   help="Paperless address, e.g. http://192.168.1.50:8000")
    p.add_argument("--token", default=os.environ.get("PAPERLESS_TOKEN"),
                   help="API token (My Profile > API Auth Token)")
    p.add_argument("--dry-run", action="store_true", help="only show what would change")
    args = p.parse_args()

    try:
        clients, third = parse_list(args.csv)
        n_serials = sum(len(s) for s in clients.values())
        print(f"{args.csv}: {len(clients)} client(s), {n_serials} serial number(s), "
              f"{len(third)} third part{'y' if len(third) == 1 else 'ies'}\n")
        if not args.url or not args.token:
            p.error("--url and --token are needed (or PAPERLESS_URL and PAPERLESS_TOKEN)")
        apply(Paperless(args.url, args.token, args.dry_run), clients, third)
    except ListError as e:
        print(f"\n[x] {e}", file=sys.stderr)
        return 1
    except FileNotFoundError as e:
        print(f"[x] File not found: {e.filename}", file=sys.stderr)
        return 1
    print("\nNew scans are sorted from now on. Documents already in Paperless: "
          "on the server run 'paperless-clients --retag'.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
