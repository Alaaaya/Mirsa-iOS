#!/usr/bin/env python3
"""Actual TCP integration tests. Run only with the Apple-built production fixture."""
import base64
import concurrent.futures
import http.client
import json
import os
from pathlib import Path
import selectors
import socket
import subprocess
import sys
import tempfile
import time


def line(process, timeout=10):
    selector = selectors.DefaultSelector()
    try:
        selector.register(process.stdout, selectors.EVENT_READ)
        if not selector.select(timeout):
            raise AssertionError("fixture output timeout")
        result = process.stdout.readline().strip()
        assert result and not result.startswith("FAIL"), result
        return result
    finally:
        selector.close()


def main():
    with tempfile.TemporaryDirectory(prefix="native-files43-") as folder:
        root = Path(folder) / "root"
        root.mkdir()
        event = Path(folder) / "import.json"
        process = subprocess.Popen([sys.argv[1], str(root), str(event)],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   text=True, bufsize=1)
        try:
            ready, port, token = line(process).split()
            assert ready == "READY"
            port = int(port)
            prefix = "/s/" + token
            authority = "127.0.0.1:" + str(port)
            count = 0

            def request(method, path="/", data=None, headers=None, status=200):
                nonlocal count
                connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    connection.request(method, prefix + path, body=data, headers=headers or {})
                    response = connection.getresponse()
                    body = response.read()
                    assert response.status == status, (method, path, response.status, body)
                    count += 1
                    return body, dict(response.getheaders())
                finally:
                    connection.close()

            def raw(payload, expected):
                nonlocal count
                with socket.create_connection(("127.0.0.1", port), timeout=5) as client:
                    client.settimeout(5)
                    client.sendall(payload)
                    response = b""
                    while b"\r\n" not in response:
                        chunk = client.recv(4096)
                        if not chunk:
                            break
                        response += chunk
                    assert response.split(b" ")[1] == str(expected).encode(), response
                    count += 1

            page, headers = request("GET")
            assert b"<!doctype html>" in page and b"Install IPA" in page
            assert headers["X-Content-Type-Options"] == "nosniff"
            request("OPTIONS", status=204)
            request("MKCOL", "/folder", status=201)
            payload = bytes(range(256)) * 1025
            request("PUT", "/folder/source.bin", payload, status=201)
            # Same live listener survives exclusive restore ownership, but no mutation does.
            process.stdin.write("exclusive\n"); process.stdin.flush()
            assert line(process) == "EXCLUSIVE"
            request("PUT", "/blocked", b"blocked", status=423)
            request("COPY", "/folder/source.bin", headers={"Destination": prefix + "/copy"}, status=423)
            request("MOVE", "/folder/source.bin", headers={"Destination": prefix + "/moved"}, status=423)
            request("DELETE", "/folder/source.bin", status=423)
            request("MKCOL", "/blocked", status=423)
            assert (root / "folder/source.bin").read_bytes() == payload
            assert sorted(p.name for p in root.iterdir()) == ["folder"]
            process.stdin.write("release\n"); process.stdin.flush()
            assert line(process) == "RELEASED"
            request("PUT", "/after-exclusive", b"ok", status=201)
            request("DELETE", "/after-exclusive", status=204)
            body, headers = request("GET", "/folder/source.bin")
            assert body == payload and headers["Content-Disposition"] == "attachment"
            body, headers = request("HEAD", "/folder/source.bin")
            assert not body and int(headers["Content-Length"]) == len(payload)
            xml, _ = request("PROPFIND", "/folder", headers={"Depth": "1"}, status=207)
            assert b"source.bin" in xml and b"multistatus" in xml
            request("COPY", "/folder/source.bin",
                    headers={"Destination": "http://" + authority + prefix + "/folder/copy.bin"}, status=201)
            assert request("GET", "/folder/copy.bin")[0] == payload
            request("MOVE", "/folder/copy.bin",
                    headers={"Destination": prefix + "/folder/moved.bin"}, status=201)
            assert request("GET", "/folder/moved.bin")[0] == payload
            request("COPY", "/folder/source.bin",
                    headers={"Destination": prefix + "/folder/moved.bin"}, status=412)
            assert request("GET", "/folder/moved.bin")[0] == payload
            request("DELETE", "/folder/moved.bin", status=204)
            request("GET", "/folder/moved.bin", status=404)
            request("GET", headers={"Origin": "https://evil.invalid"}, status=403)
            request("GET", headers={"Host": "evil.invalid"}, status=403)
            request("GET", headers={"Sec-Fetch-Site": "cross-site"}, status=403)
            raw(("GET /s/wrong/ HTTP/1.1\r\nHost: " + authority + "\r\n\r\n").encode(), 401)
            request("GET", "/%2e%2e/secret", status=403)
            request("PUT", "/oversize", headers={"Content-Length": "1073741825"}, status=413)
            raw(("PUT " + prefix + "/bad HTTP/1.1\r\nHost: " + authority +
                 "\r\nContent-Length: 0\r\nContent-Length: 1\r\n\r\n").encode(), 400)
            raw(("PUT " + prefix + "/bad HTTP/1.1\r\nHost: " + authority +
                 "\r\nTransfer-Encoding: chunked\r\n\r\n").encode(), 400)
            raw(("GET " + prefix + "/ HTTP/1.1\r\nHost: " + authority +
                 "\r\nPadding: " + "a" * 17000 + "\r\n\r\n").encode(), 431)
            ipa = b"PK\x03\x04native-import-fixture"
            request("POST", "/upload", ipa)
            deadline = time.monotonic() + 3
            while not event.exists() and time.monotonic() < deadline:
                time.sleep(.01)
            imported = json.loads(event.read_text())
            assert base64.b64decode(imported["base64"]) == ipa
            assert imported["temporaryFileRemoved"]
            count += 1

            # A sparse local source avoids transferring or allocating a GiB in Python.
            # Observe real staging before revocation, rather than merely racing request submission.
            large = root / "large.bin"
            with large.open("wb") as file:
                file.truncate(1073741824)
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as executor:
                def copying():
                    try:
                        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=8)
                        connection.request("COPY", prefix + "/large.bin",
                                           headers={"Destination": prefix + "/cancelled.bin"})
                        response = connection.getresponse()
                        return response.status, response.read()
                    except (OSError, http.client.HTTPException):
                        return None
                    finally:
                        connection.close()
                future = executor.submit(copying)
                deadline = time.monotonic() + 5
                while not list(root.glob(".mirsa-transfer-*")):
                    assert not future.done(), "COPY completed before cancellation could be observed"
                    assert time.monotonic() < deadline, "COPY never began staging"
                    time.sleep(.001)
                start = time.monotonic()
                process.stdin.write("stop\n")
                process.stdin.flush()
                assert line(process, 4) == "STOPPED"
                result = future.result(timeout=4)
                assert result is None or result[0] != 201, result
                assert time.monotonic() - start < 4
            assert not (root / "cancelled.bin").exists()
            assert not list(root.glob(".mirsa-transfer-*")), "cancelled COPY left staging"
            try:
                request("GET")
            except (OSError, http.client.HTTPException):
                pass
            else:
                raise AssertionError("listener still accepts after revocation")
            count += 3
            process.stdin.write("quit\n")
            process.stdin.flush()
            assert process.wait(timeout=3) == 0
            print("PASS", count, "real Apple Network.framework socket checks")
        finally:
            if process.poll() is None:
                process.kill()
            process.wait(timeout=3)


if __name__ == "__main__":
    main()
