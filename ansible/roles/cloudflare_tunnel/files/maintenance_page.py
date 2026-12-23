#!/usr/bin/env python3
"""The maintenance page's server (INSTANCE-MAINTENANCE): one page, answered with 503 to every request, on 127.0.0.1 only.

cloudflared sends it the hostnames of the instances in maintenance. It reads no path, runs nothing and logs nothing: a
request is read up to the end of its headers, only to tell a HEAD, which gets no body. Whatever else the client sends is
read and dropped, up to a limit, so that closing the connection doesn't cut the answer off.

    maintenance_page.py <the page's file>
"""
import errno
import socket
import sys
import time
from concurrent.futures import ThreadPoolExecutor

ADDRESS = ("127.0.0.1", 20250)
WORKERS = 16
HEADERS = 64 * 1024
DROPPED = 8 * 1024 * 1024
SECONDS = 10
# What accept() fails with while too much is open, or for a client that has gone: the next one may be answered.
PASSING = {errno.EMFILE, errno.ENFILE, errno.ENOBUFS, errno.ENOMEM, errno.ECONNABORTED}


def answer(page):
    """The page's whole answer: its head, and the head with the page."""
    head = ("HTTP/1.1 503 Service Unavailable\r\n"
            "Content-Type: text/html; charset=utf-8\r\n"
            f"Content-Length: {len(page)}\r\n"
            "Cache-Control: no-store\r\n"
            "Retry-After: 300\r\n"
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n"
            "X-Content-Type-Options: nosniff\r\n"
            "Connection: close\r\n\r\n").encode()
    return head, head + page


def serve(client, head, whole):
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
            client.sendall(head if asked.startswith(b"HEAD ") else whole)
            client.shutdown(socket.SHUT_WR)
            dropped = 0
            while dropped < DROPPED and time.monotonic() < deadline:
                got = client.recv(65536)
                if not got:
                    return
                dropped += len(got)
    except OSError:
        return


def main(path):
    with open(path, "rb") as file:
        head, whole = answer(file.read())
    with ThreadPoolExecutor(WORKERS) as pool, socket.create_server(ADDRESS, backlog=128) as server:
        while True:
            try:
                client, _ = server.accept()
            except OSError as error:
                if error.errno not in PASSING:
                    raise
                time.sleep(0.1)
                continue
            pool.submit(serve, client, head, whole)


if __name__ == "__main__":
    main(sys.argv[1])
