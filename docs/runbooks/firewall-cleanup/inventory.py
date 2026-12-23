#!/usr/bin/env python3
"""Every OPNsense firewall rule, NAT rule and alias, as Markdown, to decide what can go (FIREWALL-CLEANUP-SPIKE, #276).

Run it from your laptop, not from the console or its worker. It only reads: every request is a GET.

    export OPNSENSE_URL=https://opnsense.example.net   # as your browser opens it
    export OPNSENSE_CA=~/opnsense-ca.pem         # only if your laptop doesn't trust OPNsense's certificate
    read -rs OPNSENSE_API_KEY; read -rs OPNSENSE_API_SECRET; export OPNSENSE_API_KEY OPNSENSE_API_SECRET
    python3 -I docs/runbooks/firewall-cleanup/inventory.py ~/Downloads/config-OPNsense-<date>.xml

The backup (System > Configuration > Backups) is for what the API leaves out: the old rules page's disabled rules and
the old outbound NAT page's rules. Without it the inventory says they're missing. Only its <filter>, <nat> and alias
sections are used. It holds password hashes and keys, so delete it afterwards.

The inventory goes to out/ beside this script, which git ignores. It has no keys, but it shows how your network is
protected and repeats your own descriptions, and this repository is public: read it before you post any of it.

Run it again after the console applies a change and diff the two files: only the console's part should differ (AC-6.2).
"""
import base64
import datetime
import http.client
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

OUT = Path(__file__).resolve().parent / "out"

# What is read. Only the fields named in this file are used from an answer: an alias's also has the user name and
# password for its URL.
READS = {
    "interfaces": "interfaces/assignment/search_item",
    "vlans": "interfaces/vlan_settings/search_item",
    "subnets": "kea/dhcpv4/search_subnet",
    "aliases": "firewall/alias/search_item",
    "filter": "firewall/filter/search_rule",
    "forwards": "firewall/d_nat/search_rule",
    "outbound": "firewall/source_nat/search_rule",
    "one_to_one": "firewall/one_to_one/search_rule",
    "npt": "firewall/npt/search_rule",
}
LABELS = {
    "interfaces": "interfaces", "vlans": "VLANs", "subnets": "Kea's subnets", "aliases": "aliases", "filter": "filter rules",
    "forwards": "port forwards", "outbound": "outbound NAT", "one_to_one": "1:1 NAT", "npt": "NPTv6",
}
RULE_COLUMNS = ["Seq", "On", "Interface", "Action", "Protocol", "Source", "Destination", "To", "Other", "Description", "Hints", "Decision", "Id"]


class NotRead(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect would send the key on to wherever it points."""

    def redirect_request(self, *args):
        return None


class Api:
    def __init__(self, url, key, secret, ca=None):
        try:
            parts = urllib.parse.urlsplit(url)
            valid = parts.hostname and parts.port != 0 and not re.search(r"[\s@?#]", url)
        except ValueError:  # a port that isn't one
            valid = False
        if not valid or parts.scheme != "https":
            raise SystemExit("OPNSENSE_URL must start with https:// and be an address your browser would open, such as https://opnsense.example.net:8443")
        self.url = url.rstrip("/")
        self.auth = "Basic " + base64.b64encode(f"{key}:{secret}".encode()).decode()
        try:
            context = ssl.create_default_context(cafile=os.path.expanduser(ca) if ca else None)
        except (OSError, ValueError):  # ssl's own errors are OSErrors
            raise SystemExit("OPNSENSE_CA isn't a certificate file that can be read (PEM)") from None
        # Python 3.13's extra checks refuse certificates that curl and browsers take. The certificate and its name are still checked.
        context.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
        # No proxy: the firewall is on this network.
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect, urllib.request.HTTPSHandler(context=context))

    def get(self, path):
        request = urllib.request.Request(f"{self.url}/api/{path}", headers={"Authorization": self.auth}, method="GET")
        try:
            with self.opener.open(request, timeout=60) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            why = {401: "the key was refused", 403: "the key's user lacks the privilege", 404: "this OPNsense doesn't have it"}.get(error.code)
            raise NotRead(f"HTTP {error.code}" + (f", {why}" if why else "")) from None
        except urllib.error.URLError as error:
            raise NotRead(str(error.reason)) from None
        except (ValueError, LookupError, OSError, http.client.HTTPException) as error:
            raise NotRead(f"no usable answer ({type(error).__name__})") from None

    def rows(self, path):
        answer = self.get(f"{path}?current=1&rowCount=-1")
        rows = answer.get("rows") if isinstance(answer, dict) else None
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            raise NotRead("the answer had no list of rows")
        total = str(answer.get("total") or 0)
        if not total.isdecimal() or int(total) > len(rows):
            raise NotRead(f"only {len(rows)} of {total[:20]} came back")
        return rows


def only_host(url):
    """A URL's scheme and host. The rest can hold a password or a token, and so can what looks like a host when a
    password has a / in it: anything in doubt is hidden whole."""
    scheme, separator, rest = url.partition("://")
    host, more = re.match(r"([^/?#]*)(.*)", rest, re.S).groups()
    host = host.rpartition("@")[2]
    if not separator or "@" in more or not re.fullmatch(r"([A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]+)?", host):
        return "(hidden)"
    return f"{scheme}://{host}"


def without_urls(text):
    """Text of any kind, each URL in it cut to its scheme and host. A URL ends at a space, never at a comma."""
    def cut(match):
        url = match.group()
        end = re.search(r"[,;.)]*$", url).group()
        return only_host(url[:len(url) - len(end)]) + end
    return re.sub(r"[A-Za-z][A-Za-z0-9+.-]*://\S*", cut, text)


def alias_content(row):
    """What an alias holds, an entry a line in OPNsense. One made from URLs shows only where they point."""
    entries = [entry.strip() for entry in str(row.get("content") or "").splitlines() if entry.strip()]
    urls = value(row, "type").startswith("url")
    return ", ".join(only_host(entry) if urls or "://" in entry else entry for entry in entries)


def cell(value):
    """A Markdown table cell: one line, no more of a URL than its host, and nothing a page would take for markup."""
    value = without_urls(re.sub(r"\s+", " ", str(value)).strip())
    return re.sub(r"([\\|`*<>\[\]])", r"\\\1", value).replace("@", "&#64;")


def table(columns, rows):
    if not rows:
        return "None.\n"
    lines = ["| " + " | ".join(columns) + " |", "|" + "---|" * len(columns)]
    return "\n".join(lines + ["| " + " | ".join(cell(row.get(c, "")) for c in columns) + " |" for row in rows]) + "\n"


def on(value):
    return str(value or "").strip().lower() not in ("", "0", "false", "none")


def value(row, field):
    return str(row.get(field) or "").strip()


def shown(row, field):
    """OPNsense's own words for a field ("%interface"), or the stored value."""
    return value(row, "%" + field) or value(row, field)


def end(address, port, negated):
    text = ("not " if negated else "") + (address or "any")
    return text + (f" port {port}" if port else "")


def rule(row, **own):
    """One rule as the tables show it. "uses" is every name it could take from an alias; "same" is what two duplicates share."""
    line = {"managed": False, "automatic": on(row.get("is_automatic")), "legacy": on(row.get("legacy")), **own}
    line["Hints"] = []
    line["managed"] = re.match(r"opw ", line["Description"]) is not None
    if line["On"] == "no":
        line["Hints"].append("off")
    if line["Description"].lower().startswith("spike "):
        line["Hints"].append("a spike's")
    return line


def names(*values):
    return {name for v in values for name in re.split(r"[\s,]+", v) if name}


def from_model(row, action=None, to=None):
    """A row of the filter, outbound NAT, 1:1 or NPTv6 list."""
    other = []
    if on(row.get("interfacenot")):
        other.append("every interface but this")
    if "quick" in row and not on(row["quick"]):
        other.append("not quick")
    if value(row, "direction") not in ("", "in"):
        other.append("direction " + value(row, "direction"))
    for field, label in (("gateway", "gateway"), ("sched", "schedule"), ("tag", "tag"), ("tagged", "tagged"), ("overload", "overload")):
        if shown(row, field):
            other.append(f"{label} {shown(row, field)}")
    source = end(shown(row, "source_net"), value(row, "source_port"), on(row.get("source_not")))
    destination = end(shown(row, "destination_net"), value(row, "destination_port"), on(row.get("destination_not")))
    return rule(
        row, Seq=value(row, "sequence"), On="yes" if on(row.get("enabled")) else "no", Interface=shown(row, "interface") or "any",
        Action=action or shown(row, "action"), Protocol=" ".join(filter(None, [shown(row, "ipprotocol"), shown(row, "protocol")])),
        Source=source, Destination=destination, To=to or "", Other=", ".join(other), Description=value(row, "description"), Id=value(row, "uuid"),
        uses=names(*(value(row, f) for f in ("source_net", "source_port", "destination_net", "destination_port", "target", "target_port", "external")), shown(row, "overload")))


def from_forward(row):
    return rule(
        row, Seq=value(row, "sequence"), On="no" if on(row.get("disabled")) else "yes", Interface=shown(row, "interface") or "any",
        Action="no redirect" if on(row.get("nordr")) else "forward",
        Protocol=" ".join(filter(None, [shown(row, "ipprotocol"), shown(row, "protocol")])),
        Source=end(shown(row, "source.network"), value(row, "source.port"), on(row.get("source.not"))),
        Destination=end(shown(row, "destination.network"), value(row, "destination.port"), on(row.get("destination.not"))),
        To=end(shown(row, "target"), value(row, "local-port"), False) if value(row, "target") else "",
        Other={"pass": "passes without a filter rule", "rule": "makes its own filter rule"}.get(value(row, "pass"), ""),
        Description=value(row, "descr"), Id=value(row, "uuid"),
        uses=names(*(value(row, f) for f in ("source.network", "source.port", "destination.network", "destination.port", "target", "local-port"))))


def from_outbound(row):
    to = end(shown(row, "target") or "the interface's address", value(row, "target_port"), False)
    return from_model(row, "no NAT" if on(row.get("nonat")) else "translate", "" if on(row.get("nonat")) else to)


def text(node, path):
    return (node.findtext(path) or "").strip()


def from_backup(node, interfaces, outbound=False):
    """A rule of the backup's <filter> or <nat><outbound>, as the old pages stored it."""
    def side(name):
        if node.find(f"{name}/any") is not None:
            return "any"
        return text(node, f"{name}/network") or text(node, f"{name}/address")

    target = text(node, "target") or text(node, "targetip")
    where = ", ".join(interfaces.get(i, i) for i in text(node, "interface").split(",") if i)
    other = [f"{label} {text(node, tag)}" for tag, label in (("direction", "direction"), ("gateway", "gateway"), ("sched", "schedule")) if text(node, tag) not in ("", "in")]
    if on(text(node, "floating")):
        other.insert(0, "floating")
    # The old outbound page kept its ports beside the addresses, not inside them.
    source_port = text(node, "source/port") or text(node, "sourceport")
    port = text(node, "destination/port") or text(node, "dstport")
    no_nat = on(text(node, "nonat"))
    return rule(
        {}, Seq="", On="no" if on(text(node, "disabled")) else "yes", Interface=where or "any",
        Action=("no NAT" if no_nat else "translate") if outbound else text(node, "type") or "pass",
        Protocol=" ".join(filter(None, [{"inet": "IPv4", "inet6": "IPv6"}.get(text(node, "ipprotocol"), text(node, "ipprotocol")), text(node, "protocol")])),
        Source=end(side("source"), source_port, on(text(node, "source/not"))),
        Destination=end(side("destination"), port, on(text(node, "destination/not"))),
        To=end(target or "the interface's address", text(node, "natport"), False) if outbound and not no_nat else "",
        Other=", ".join(other), Description=text(node, "descr"), Id=node.get("uuid") or "",
        uses=names(side("source"), source_port, side("destination"), port, target, text(node, "natport")), legacy=True)


def read_backup(path, interfaces):
    """The old pages' filter and outbound rules, and the names in the old alias section. Nothing else in the file is used."""
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError, ValueError, LookupError) as error:  # the last two: an encoding Python doesn't know
        raise SystemExit(f"The backup couldn't be read ({type(error).__name__}). An encrypted backup won't do: download it without a password.") from None
    if root.tag != "opnsense":
        raise SystemExit("That file isn't an OPNsense configuration backup.")
    return {
        "filter": [from_backup(node, interfaces) for node in root.findall("filter/rule")],
        "outbound": [from_backup(node, interfaces, outbound=True) for node in root.findall("nat/outbound/rule")],
        "mode": text(root, "nat/outbound/mode") or "automatic",
        "aliases": {text(node, "name") for node in root.findall("OPNsense/Firewall/Alias/aliases/alias")} | {text(node, "name") for node in root.findall("aliases/alias")},
    }


def mark_duplicates(rules):
    """Marks each rule that repeats an earlier one that is on, apart from its description."""
    seen = {}
    for line in rules:
        if line["On"] == "no":
            continue
        same = tuple(line[c] for c in ("Interface", "Action", "Protocol", "Source", "Destination", "To", "Other"))
        if same in seen:
            first = seen[same]
            line["Hints"].append("same as " + (first["Description"] or first["Id"] or "an earlier rule"))
        seen.setdefault(same, line)


def alias_lines(rows, rules):
    contents = {value(row, "name"): names(value(row, "content")) for row in rows}
    lines = []
    for row in rows:
        name = value(row, "name")
        used = sum(name in line["uses"] for line in rules)
        within = sorted(other for other, items in contents.items() if name in items and other != name)
        hints = [] if on(row.get("enabled")) else ["off"]
        if not used and not within:
            hints.append("no rule here uses it")
        if value(row, "description").lower().startswith("spike "):
            hints.append("a spike's")
        by = ([f"{used} rule{'' if used == 1 else 's'}"] if used else []) + ["alias " + other for other in within]
        lines.append({
            "Name": name, "On": "yes" if on(row.get("enabled")) else "no", "Type": shown(row, "type"), "Content": alias_content(row),
            "Used by": ", ".join(by), "Description": value(row, "description"), "Hints": ", ".join(hints), "Id": value(row, "uuid"),
            # OPNsense's own (bogons, sshlockout and the like) and each interface's network.
            "automatic": value(row, "type") == "internal" or not re.fullmatch(r"[0-9a-f-]{36}", value(row, "uuid")), "managed": name.startswith("opw_"),
        })
    return lines


def build(read, backup_path=None):
    """The inventory's Markdown, and whether everything was read. read(path) gives a listing's rows or raises NotRead."""
    got, missing = {}, []
    for name, path in READS.items():
        try:
            got[name] = read(path)
        except NotRead as error:
            got[name] = []
            missing.append(f"{LABELS[name]}: {error}")
    complete = not missing

    interfaces = {value(row, "identifier"): value(row, "descr") or value(row, "identifier").upper() for row in got["interfaces"]}
    backup = read_backup(backup_path, interfaces) if backup_path else None

    filters = [from_model(row) for row in got["filter"]]
    forwards = [from_forward(row) for row in got["forwards"]]
    outbound = [from_outbound(row) for row in got["outbound"]]
    others = [from_model(row, "1:1", end(value(row, "external"), "", False)) for row in got["one_to_one"]] + [from_model(row, "NPTv6") for row in got["npt"]]

    old = [line for line in filters if line["legacy"] and not line["automatic"]]
    new = [line for line in filters if not line["legacy"]]
    automatic = [line for line in filters if line["legacy"] and line["automatic"]] + [line for line in forwards + outbound if line["automatic"]]
    notes = []
    if backup:
        enabled = sum(line["On"] == "yes" for line in backup["filter"])
        if enabled != len(old):
            notes.append(f"The backup has {enabled} enabled rules from the old rules page and OPNsense runs {len(old)}: either the backup is out of date, "
                         "some of them have no date (then they're under OPNsense's own), or a change wasn't applied. The backup's are listed.")
        old = backup["filter"]
        if backup["mode"] in ("automatic", "disabled"):
            notes.append(f"Outbound NAT is set to {backup['mode']}: rules on its pages do nothing, and the API leaves out the new page's.")
    else:
        complete = False
        missing.append("the old rules page's disabled rules and the old outbound NAT page's rules: run it again with a config backup")
    old_outbound = backup["outbound"] if backup else []

    everything = new + old + forwards + outbound + old_outbound + others
    mark_duplicates(new + old)
    for group in (forwards, outbound + old_outbound, others):
        mark_duplicates([line for line in group if not line["automatic"]])
    aliases = alias_lines(got["aliases"], everything + automatic)
    for line in everything + automatic:
        line["Hints"] = ", ".join(line["Hints"])
    if backup:
        gone = sorted(backup["aliases"] - {a["Name"] for a in aliases} - {""}) if got["aliases"] else []
        if gone:
            notes.append("Aliases in the backup that OPNsense doesn't have now: " + ", ".join(cell(name) for name in gone) + ".")

    def by_hand(rules):
        return [line for line in rules if not line["managed"] and not line["automatic"]]

    vlans = {value(row, "vlanif"): value(row, "tag") for row in got["vlans"]}
    page = ["# OPNsense firewall inventory\n"]
    if missing:
        page.append("**Not complete.** Missing:\n\n" + "\n".join("- " + cell(line) for line in missing) + "\n")
    page += [note + "\n" for note in notes]
    page.append("Fill in **Decision** with keep, replace or remove, and why. Hints come from the rules' text alone: check before you act on one.\n")
    for title, rules in (("Filter rules", new), ("Filter rules from the old rules page", old), ("Port forwards", forwards), ("Outbound NAT", outbound),
                         ("Outbound NAT from the old page", old_outbound), ("1:1 NAT and NPTv6", others)):
        page.append(f"## {title}\n\n" + table(RULE_COLUMNS, by_hand(rules)))
    alias_columns = ["Name", "On", "Type", "Content", "Used by", "Description", "Hints", "Decision", "Id"]
    page.append("## Aliases\n\n" + table(alias_columns, [a for a in aliases if not a["managed"] and not a["automatic"]]))
    page.append("## Interfaces\n\n" + table(["Id", "Name", "Device", "VLAN", "Address", "On"], [
        {"Id": value(r, "identifier"), "Name": value(r, "descr"), "Device": value(r, "if"), "VLAN": vlans.get(value(r, "if"), ""),
         "Address": value(r, "ipaddr") or shown(r, "type4"), "On": "yes" if on(r.get("enable")) else "no"} for r in got["interfaces"]]))
    spare = [{"Device": d, "VLAN": tag} for d, tag in vlans.items() if d not in {value(r, "if") for r in got["interfaces"]}]
    page.append("## VLANs with no interface\n\n" + table(["Device", "VLAN"], spare))
    page.append("## Kea's subnets\n\n" + table(["Subnet", "Pools", "Description"], [
        {"Subnet": value(r, "subnet"), "Pools": value(r, "pools"), "Description": value(r, "description")} for r in got["subnets"]]))
    page.append("# Left out of the cleanup\n")
    page.append("## OPNsense's own rules\n\n" + table([c for c in RULE_COLUMNS if c not in ("Decision", "Hints", "Seq")], automatic))
    page.append("## OPNsense's own aliases\n\n" + table(["Name", "Type", "Used by"], [a for a in aliases if a["automatic"]]))
    page.append("## The console's rules\n\nTerraform owns these (described `opw ...`).\n\n"
                + table([c for c in RULE_COLUMNS if c != "Decision"], [line for line in everything if line["managed"]]))
    page.append("## The console's aliases\n\n" + table([c for c in alias_columns if c != "Decision"], [a for a in aliases if a["managed"]]))
    return "\n".join(page), complete


def main(args):
    if len(args) > 1 or (args and args[0].startswith("-")):
        raise SystemExit(__doc__)
    unset = [name for name in ("OPNSENSE_URL", "OPNSENSE_API_KEY", "OPNSENSE_API_SECRET") if not os.environ.get(name)]
    if unset:
        raise SystemExit("Set " + ", ".join(unset) + " first. How:\n\n" + __doc__)
    api = Api(os.environ["OPNSENSE_URL"], os.environ["OPNSENSE_API_KEY"], os.environ["OPNSENSE_API_SECRET"], os.environ.get("OPNSENSE_CA"))
    page, complete = build(api.rows, args[0] if args else None)
    OUT.mkdir(mode=0o700, exist_ok=True)
    OUT.chmod(0o700)
    path = OUT / f"inventory-{datetime.datetime.now():%Y-%m-%d-%H%M%S}.md"
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as file:
        file.write(page)
    print(f"Wrote {path}")
    if not complete:
        print("It isn't complete: its first lines say what is missing.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
