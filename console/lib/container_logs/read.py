"""One container's last log lines, with its own secrets hidden before anything leaves the instance (SERVICE-TABS-DOCKER).

    read.py <container> <lines>

Run as root over SSH by the console's container_logs run. Prints one JSON object: {"lines": [[time, text, whether its end was cut off], ...],
"more": whether older ones of those asked for were left out}, or {"error": "docker" | "gone" | "logs"}. Writes no file.

Hidden here, since only the instance knows them: the values in the container's own environment whose names look like a
secret's, and the password of a URL in it. The console never learns them, and nothing here says which they were.
"""
import base64
import collections
import json
import re
import subprocess
import sys
import urllib.parse

SECRET_NAME = re.compile(r"PASS|PWD|SECRET|TOKEN|KEY|DSN|CREDENTIAL|AUTH|SALT|PRIVATE|COOKIE", re.I)
URL_PASSWORD = re.compile(r"[a-z][a-z0-9+.-]*://[^\s/:@]*:([^\s/@]+)@", re.I)
HIDDEN = "[hidden]"
SHORTEST = 8
# Read of a line, before it is hidden in; then sent, twice what the console shows, so that no secret is cut at its edge
# before the console has looked for its own.
LINE_READ = 65536
LINE_SENT = 8000
TOTAL_SENT = 2 * 1024 * 1024 - 64 * 1024
ESCAPES = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-_]|[\x00-\x08\x0b-\x1f\x7f]")


def forms(value):
    """The value as programs print it: as it is, in a URL, in JSON, and base64."""
    raw = value.encode("utf-8", "surrogateescape")
    clean = raw.decode("utf-8", "replace")
    return {clean, urllib.parse.quote(raw, safe=""), urllib.parse.quote_plus(raw), json.dumps(clean)[1:-1],
            json.dumps(clean, ensure_ascii=False)[1:-1], base64.b64encode(raw).decode().rstrip("="),
            base64.urlsafe_b64encode(raw).decode().rstrip("=")}


def secrets(environment):
    found = set()
    for entry in environment or []:
        name, _, value = entry.partition("=")
        values = [m for m in URL_PASSWORD.findall(value)]
        values += [urllib.parse.unquote(v) for v in values]
        if SECRET_NAME.search(name):
            values += [value, *value.splitlines()]
        for one in values:
            if len(one) >= SHORTEST:
                found |= {f for f in forms(one) if len(f) >= SHORTEST}
    return sorted(found, key=len, reverse=True)


def hide(text, words):
    for word in words:
        text = text.replace(word, HIDDEN)
    return text


def main(name, count):
    inspect = subprocess.run(["docker", "container", "inspect", "--format", "{{json .Config.Env}}", name],
                             capture_output=True, text=True, timeout=10, check=False)
    if inspect.returncode != 0:
        up = subprocess.run(["docker", "info", "--format", "{{.ServerVersion}}"], capture_output=True, timeout=10, check=False)
        return {"error": "gone" if up.returncode == 0 else "docker"}
    pattern = secrets(json.loads(inspect.stdout))

    logs = subprocess.Popen(["docker", "container", "logs", "--timestamps", "--tail", str(count), name],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    kept = collections.deque()
    size = 0
    more = False
    while True:
        raw = logs.stdout.readline(LINE_READ)
        if not raw:
            break
        rest = raw
        short = len(raw) >= LINE_READ and not raw.endswith(b"\n")
        while rest and not rest.endswith(b"\n"):  # a longer line: its end is never shown
            rest = logs.stdout.readline(LINE_READ)
        time, _, text = raw.decode("utf-8", "replace").rstrip("\r\n").partition(" ")
        text = hide(ESCAPES.sub("", text), pattern)
        if short and pattern:  # its last characters may be part of a secret
            text = text[:-len(pattern[0])]
        kept.append([time[:19], text[:LINE_SENT], short or len(text) > LINE_SENT])
        text = text[:LINE_SENT]
        size += len(json.dumps(text)) + 32
        while size > TOTAL_SENT:
            size -= len(json.dumps(kept.popleft()[1])) + 32
            more = True
    if logs.wait(timeout=10) != 0:
        return {"error": "logs"}
    return {"lines": list(kept), "more": more}


if __name__ == "__main__":
    print(json.dumps(main(sys.argv[1], int(sys.argv[2]))))
