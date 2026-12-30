"""For the build: connects to the installed Dropferry as a phone would, and sends a file both ways."""
import base64
import hashlib
import http.client
import json
import os
import ssl
import sys
import threading
import time
import urllib.request
from pathlib import Path

data = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(os.environ["LOCALAPPDATA"]) / "DropferryApp"
for _ in range(60):
    if (data / "running.json").exists():
        break
    time.sleep(.5)
window = json.loads((data / "running.json").read_text())["url"]


def ask(what, body=None, method=None):
    request = urllib.request.Request(window + what, body, {"X-Dropferry": "1"}, method=method)
    return urllib.request.urlopen(request, timeout=20).read()


def phone(method, path, body=None, key=""):
    context = ssl.create_default_context()
    context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
    link = http.client.HTTPSConnection("127.0.0.1", 8918, context=context, timeout=30)
    link.request(method, path, body, {"X-Dropferry-Key": key})
    answer = link.getresponse()
    return answer.status, answer.read()


def text(part):
    return base64.urlsafe_b64encode(part).decode().rstrip("=")


assert b"<svg" in ask("pair", b""), "the QR code"
part = os.urandom(32)
talk = json.loads(phone("POST", "/nearby/start", json.dumps({"promise": text(hashlib.sha256(part).digest())}))[1])
result = []
threading.Thread(target=lambda: result.append(
    phone("POST", "/nearby/reveal", json.dumps({"id": talk["id"], "part": text(part), "name": "CI phone"})))).start()
while not (asking := json.loads(ask("state"))["pairing"]["asking"]):
    time.sleep(.1)
ask("pair/yes", asking["id"].encode())
while not result:
    time.sleep(.1)
key = json.loads(result[0][1])["key"]
assert phone("PUT", "/v1/upload/hello.txt", b"hello", key)[0] == 201
assert [f["name"] for f in json.loads(ask("state"))["files"]] == ["hello.txt"]
ask("send/back.txt", b"back", "PUT")
assert phone("GET", "/v1/file/back.txt", key=key) == (200, b"back")
assert b"Dropferry" in ask("") and ask("icon")
ask("setting", b'["name", "CI PC"]')
assert json.loads(phone("GET", "/v1/hello", key=key)[1])["name"] == "CI PC"
if json.loads(ask("state"))["login"] is not None:  # not in the Store package, where only Windows can change it
    for wanted in (False, True):
        ask("setting", json.dumps(["login", wanted]).encode())
        assert json.loads(ask("state"))["login"] is wanted, "start with Windows"
print("the installed app works", sys.version)
