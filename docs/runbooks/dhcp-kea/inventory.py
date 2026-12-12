#!/usr/bin/env python3
"""ISC DHCPv4's settings from an OPNsense configuration backup, for the move to Kea (DHCP-KEA, #209).

Usage: python3 -I inventory.py config-OPNsense-<date>.xml > isc-inventory.md

Reads only <interfaces> (each interface's name, device and address) and <dhcpd> (ISC's per-interface settings and
static mappings), and prints them as Markdown. Nothing else in the backup is read or printed: the backup holds
password hashes, keys and certificates, so keep the file itself off shared drives and delete it when the move is done.
"""
import sys
import xml.etree.ElementTree as ET

# Per-interface ISC settings worth carrying to Kea, as config.xml names them. Anything else set is listed under "other".
KNOWN = {
    "enable": "Enabled",
    "range/from": "Range from",
    "range/to": "Range to",
    "defaultleasetime": "Default lease time (s)",
    "maxleasetime": "Max lease time (s)",
    "gateway": "Gateway",
    "domain": "Domain",
    "domainsearchlist": "Domain search list",
    "dnsserver": "DNS servers",
    "ntpserver": "NTP servers",
    "denyunknown": "Deny unknown clients",
}
SKIP = {"staticmap", "range", "numberoptions"}
SECRET = ("key", "secret", "password")


def cell(value):
    """A Markdown table cell: no pipes or line breaks."""
    return value.replace("|", "\\|").replace("\n", " ")


def shown(tag, value):
    return "(masked)" if any(word in tag.lower() for word in SECRET) else cell(value)


def text(node, path):
    found = node.findall(path)
    values = [(f.text or "").strip() for f in found]
    return ", ".join(v for v in values if v) or ("yes" if found and path in ("enable", "denyunknown") else "")


def main(path):
    root = ET.parse(path).getroot()
    interfaces = root.find("interfaces")
    dhcpd = root.find("dhcpd")
    if dhcpd is None or len(dhcpd) == 0:
        print("No ISC DHCPv4 settings found in this backup.")
        return
    for iface in dhcpd:
        name = iface.tag
        info = interfaces.find(name) if interfaces is not None else None
        if info is None:
            print(f"## {name} (not in <interfaces>)\n")
        else:
            address = f"{text(info, 'ipaddr')}/{text(info, 'subnet')}"
            print(f"## {name} ({text(info, 'descr') or 'no description'}, {text(info, 'if')}, {address})\n")
        if text(iface, "enable") in ("", "0"):
            print("ISC is **off** on this interface.\n")
        print("| Setting | Value |\n|---|---|")
        for key, label in KNOWN.items():
            value = text(iface, key)
            if key in ("enable", "denyunknown"):
                value = "yes" if value not in ("", "0") else ""
            if value:
                print(f"| {label} | {cell(value)} |")
        for child in iface:
            if child.tag in SKIP or child.tag in {k.split('/')[0] for k in KNOWN}:
                continue
            if len(child):
                print(f"| other: {child.tag} | (nested settings, such as an additional pool: see the GUI) |")
            elif (child.text or "").strip():
                print(f"| other: {child.tag} | {shown(child.tag, child.text.strip())} |")
        for option in iface.findall("numberoptions/item"):
            print(f"| option {text(option, 'number')} ({text(option, 'type')}) | {text(option, 'value')} |")
        maps = iface.findall("staticmap")
        print(f"\n{len(maps)} static mapping{'s' if len(maps) != 1 else ''}" + (":\n" if maps else ".\n"))
        if maps:
            print("| MAC | Client ID | Address | Hostname | Description | Other |\n|---|---|---|---|---|---|")
            for m in maps:
                main = {"mac", "cid", "ipaddr", "hostname", "descr"}
                other = ", ".join(f"{c.tag}={shown(c.tag, (c.text or '').strip())}" for c in m if c.tag not in main and (c.text or "").strip())
                cols = [text(m, "mac") or "(none)", text(m, "cid"), text(m, "ipaddr"), text(m, "hostname"), text(m, "descr"), other]
                print("| " + " | ".join(cell(c) for c in cols) + " |")
            print()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
