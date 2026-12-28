#!/usr/bin/env python3
"""What visitors get in maintenance (INSTANCE-MAINTENANCE, MAINTENANCE-JSON), on 127.0.0.1 only: one page with 503, or, for a
hostname that has its own, JSON with its HTTP code, whatever the path and method.

cloudflared sends it the hostnames of the instances in maintenance. It reads no path, runs nothing and logs nothing: a
request is read up to the end of its headers, to tell its hostname, a HEAD, which gets no body, and a browser's question
before a request to another site (CORS). Whatever else the client sends is read and dropped, up to a limit, so that
closing the connection doesn't cut the answer off.

The answers are a file that tunnel_state.py writes, {hostname: {"code", "body"}}, read for each request, so a new one
restarts nothing. Whatever isn't sure to be a hostname's own answer is the page: no file, one that can't be read, a
hostname that isn't in it, and a request with no Host or more than one.

    maintenance_page.py <the page's file> <the answers' file>
"""
import errno
import json
import re
import socket
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from http import HTTPStatus

ADDRESS = ("127.0.0.1", 20250)
WORKERS = 16
HEADERS = 64 * 1024
DROPPED = 8 * 1024 * 1024
SECONDS = 10
# How long a client is told to wait, with the codes that say it is for a while.
RETRY = "Retry-After: 300\r\n"
RETRIED = {429, 503}
# What a browser may ask for by name: a method, and a list of headers.
METHOD = re.compile(r"[A-Za-z-]{1,32}")
FIELDS = re.compile(r"[A-Za-z0-9_-]+(?:[ \t]*,[ \t]*[A-Za-z0-9_-]+)*")
# What accept() fails with while too much is open, or for a client that has gone: the next one may be answered.
PASSING = {errno.EMFILE, errno.ENFILE, errno.ENOBUFS, errno.ENOMEM, errno.ECONNABORTED}


def answer(page):
    """The page's whole answer: its head, and the head with the page."""
    head = ("HTTP/1.1 503 Service Unavailable\r\n"
            "Content-Type: text/html; charset=utf-8\r\n"
            f"Content-Length: {len(page)}\r\n"
            "Cache-Control: no-store\r\n"
            f"{RETRY}"
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n"
            "X-Content-Type-Options: nosniff\r\n"
            "Connection: close\r\n\r\n").encode()
    return head, head + page


def json_answer(code, body):
    """The JSON's whole answer, the same way. Any site's page may read it: it is public."""
    try:
        reason = HTTPStatus(code).phrase
    except ValueError:
        reason = ""
    head = (f"HTTP/1.1 {code} {reason}\r\n"
            "Content-Type: application/json\r\n"
            f"Content-Length: {len(body)}\r\n"
            "Cache-Control: no-store\r\n"
            f"{RETRY if code in RETRIED else ''}"
            "Access-Control-Allow-Origin: *\r\n"
            "X-Content-Type-Options: nosniff\r\n"
            "Connection: close\r\n\r\n").encode()
    return head, head + body


def allowed(headers):
    """What a browser asks before it sends another site's request: yes, to the method and the headers it names."""
    asked = (("Access-Control-Allow-Methods", METHOD, headers["access-control-request-method"][0]),
             ("Access-Control-Allow-Headers", FIELDS, headers.get("access-control-request-headers", [""])[0]))
    named = "".join(f"{name}: {value}\r\n" for name, pattern, value in asked if pattern.fullmatch(value))
    return ("HTTP/1.1 204 No Content\r\n"
            "Access-Control-Allow-Origin: *\r\n"
            f"{named}"
            "Cache-Control: no-store\r\n"
            "Connection: close\r\n\r\n").encode()


def fields(asked):
    """The request's headers, each name with every value it has."""
    found = {}
    for line in asked.split(b"\r\n\r\n", 1)[0].decode("latin-1").split("\r\n")[1:]:
        name, colon, value = line.partition(":")
        if colon:
            found.setdefault(name.lower(), []).append(value.strip())
    return found


def own_answer(path, headers):
    """(code, body) for the request's hostname, or None for the page."""
    hosts = headers.get("host", [])
    if len(hosts) != 1:
        return None
    try:
        with open(path, encoding="utf-8") as file:
            found = json.load(file).get(re.sub(r":[0-9]*$", "", hosts[0]).lower())
        return found and (int(found["code"]), found["body"].encode())
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        return None


def reply(asked, page, path):
    """What this request gets. page: the page's answer, as answer() has it."""
    headers = fields(asked)
    own = own_answer(path, headers)
    if own and asked.startswith(b"OPTIONS ") and "origin" in headers and "access-control-request-method" in headers:
        return allowed(headers)
    head, whole = json_answer(*own) if own else page
    return head if asked.startswith(b"HEAD ") else whole


def serve(client, page, path):
    """One request. A client that is slow, or sends no request, is let go after SECONDS."""
    deadline = time.monotonic() + SECONDS
    try:
        with client:
            client.settimeout(SECONDS)
            asked = b""
            while b"\r\n\r\n" not in asked and len(asked) < HEADERS:
                got = client.recv(4096)
                if not got or time.monotonic() > deadline:
                    return
                asked += got
            client.sendall(reply(asked, page, path))
            client.shutdown(socket.SHUT_WR)
            dropped = 0
            while dropped < DROPPED and time.monotonic() < deadline:
                got = client.recv(65536)
                if not got:
                    return
                dropped += len(got)
    except OSError:
        return


def main(page_path, answers_path):
    with open(page_path, "rb") as file:
        page = answer(file.read())
    with ThreadPoolExecutor(WORKERS) as pool, socket.create_server(ADDRESS, backlog=128) as server:
        while True:
            try:
                client, _ = server.accept()
            except OSError as error:
                if error.errno not in PASSING:
                    raise
                time.sleep(0.1)
                continue
            pool.submit(serve, client, page, answers_path)


if __name__ == "__main__":
    main(*sys.argv[1:3])
