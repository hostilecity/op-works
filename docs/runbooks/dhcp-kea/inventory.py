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
        descr = text(info, "descr") if info is not None else ""
        device = text(info, "if") if info is not None else ""
        address = f"{text(info, 'ipaddr')}/{text(info, 'subnet')}" if info is not None else ""
        print(f"## {name} ({descr or 'no description'}, {device}, {address})\n")
        print("| Setting | Value |\n|---|---|")
        for key, label in KNOWN.items():
            value = text(iface, key)
            if value:
                print(f"| {label} | {value} |")
        for child in iface:
            if child.tag not in SKIP and child.tag not in {k.split('/')[0] for k in KNOWN} and (child.text or "").strip():
                print(f"| other: {child.tag} | {child.text.strip()} |")
        for option in iface.findall("numberoptions/item"):
            print(f"| option {text(option, 'number')} ({text(option, 'type')}) | {text(option, 'value')} |")
        maps = iface.findall("staticmap")
        print(f"\n{len(maps)} static mapping{'s' if len(maps) != 1 else ''}" + (":\n" if maps else ".\n"))
        if maps:
            print("| MAC | Address | Hostname | Description |\n|---|---|---|---|")
            for m in maps:
                print(f"| {text(m, 'mac')} | {text(m, 'ipaddr')} | {text(m, 'hostname')} | {text(m, 'descr')} |")
            print()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
