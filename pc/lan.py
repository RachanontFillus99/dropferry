"""The part of Dropferry that phones talk to: HTTPS on the home network, for paired devices only.

- Every device gets its own random key when it is paired. Only a hash of it is kept here, and removing a device
  makes its key worthless at once.
- The QR code holds the fingerprint of this PC's certificate. The phone refuses every other certificate, so
  nobody in between can pretend to be this PC.
- The code in the QR works once, for two minutes, and someone at the PC has to say yes.
- Without the QR (the PC picked from a list, or its address typed) the phone cannot know the certificate yet. Then
  both screens show six digits made from the certificate and from a random part of each side, and people say yes on
  both. Whoever sits in between has another certificate, so the digits differ. The phone promises its part (a
  hash) before the PC tells its own, so nobody can search for parts that give the same digits.
- No history is kept. Files waiting for a phone go away an hour after it got them, or after a week.
"""
import base64
import ctypes
import datetime
import hashlib
import ipaddress
import json
import math
import mimetypes
import os
import secrets
import shutil
import socket
import socketserver
import ssl
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote, urlencode, urlsplit

import nearby


def package():
    """The family name that Windows gives a program from the Microsoft Store, or "" for every other copy."""
    if os.name != "nt":
        return ""
    size = ctypes.c_uint32(256)
    name = ctypes.create_unicode_buffer(size.value)
    return "" if ctypes.windll.kernel32.GetCurrentPackageFamilyName(ctypes.byref(size), name) else name.value


def data_folder(family, base):
    """From the Store, the full path to the package's own folder: Edge sees the same one, and Windows empties it when
    the app is removed."""
    return base / "Packages" / family / "LocalCache" / "Local" / "DropferryApp" if family else base / "DropferryApp"


PACKAGE = package()
DATA = Path(os.environ.get("DROPFERRY_DATA") or data_folder(PACKAGE, Path(os.environ.get("LOCALAPPDATA", Path.home() / ".local/share"))))
SETTINGS, SAVING = DATA / "settings.json", threading.Lock()
DOWNLOADS = Path.home() / "Downloads" / "Dropferry"


# What the user can set in the window: the value at first, and what is allowed.
CHOICES = {"theme": ("system", "light", "dark"), "language": ("system", "en", "nb", "th"), "motion": (True, False),
           "notify": (True, False), "clipboard": (True, False), "keep": (7, 1, 30)}


def settings():
    """All settings. A missing or damaged one gets its first value."""
    try:
        saved = json.loads(SETTINGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        saved = {}
    saved = saved if isinstance(saved, dict) else {}
    good = {key: next((v for v in allowed if type(v) is type(saved.get(key)) and v == saved[key]), allowed[0])
            for key, allowed in CHOICES.items()}
    return good | {key: saved[key] if isinstance(saved.get(key), str) else "" for key in ("inbox", "name")}


def change_setting(key, value):
    if key == "name" and isinstance(value, str):
        value = clean_device_name(value) if value.strip() else ""
    elif not any(type(v) is type(value) and v == value for v in CHOICES.get(key, ())):
        raise ValueError(key)
    save_setting(key, value)


def save_setting(key, value):
    with SAVING:
        write_private(SETTINGS, json.dumps(settings() | {key: value}, ensure_ascii=False).encode())


def pc_name():
    """What phones call this PC."""
    return settings()["name"] or socket.gethostname()


def chosen_inbox():
    """Where received files go: what the user chose in the window, or Downloads."""
    chosen = Path(settings()["inbox"])
    return chosen if chosen.is_absolute() else DOWNLOADS


INBOX = Path(os.environ.get("DROPFERRY_INBOX") or chosen_inbox())
OUTBOX = DATA / "outbox"
PORT = int(os.environ.get("DROPFERRY_PORT", "8918"))
CODE_LIFETIME = float(os.environ.get("DROPFERRY_CODE_SECONDS", "120"))
ANSWER_TIME = 60
NEARBY_TRIES = 5  # a guess at the six digits is one in a million, so nobody gets many
KEEP_DELIVERED = 3600
SPARE_DISK = 500_000_000
STRANGER_TIME = 15
CONNECTIONS, CONNECTIONS_PER_ADDRESS = 64, 12
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
NETWORKS = [ipaddress.ip_network(n) for n in ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
                                              "169.254.0.0/16", "100.64.0.0/10")]  # the last one is Tailscale
# Files that only show something. Everything else gets the mark that makes Windows ask first, and the window
# shows it in the folder instead of opening it. A list of dangerous types would never be complete.
HARMLESS = set(".jpg .jpeg .png .gif .webp .bmp .tif .tiff .heic .heif .avif .dng .raw .mov .mp4 .m4v .avi .mkv .webm .mp3 .m4a "
               ".aac .wav .flac .ogg .aiff .caf .txt .md .csv .log .json .pdf .docx .xlsx .pptx .odt .ods .odp .rtf .epub "
               ".pages .numbers .key .zip .7z .rar .gz .tar .vcf .ics .srt .vtt".split())
# These only show something in Windows' own simple viewers. All others, also documents and archives, are marked as
# coming from another device: Office then opens them read-only, and what comes out of an archive stays marked.
UNMARKED = set(".jpg .jpeg .png .gif .webp .bmp .tif .tiff .heic .heif .avif .dng .raw .mov .mp4 .m4v .avi .mkv .webm .mp3 "
               ".m4a .aac .wav .flac .ogg .aiff .caf .txt .log".split())
# Windows reads these as soon as their folder is shown, and may then sign in to a computer named inside. So they
# get another ending and stay ordinary files.
TRAPS = {".lnk", ".url", ".scf", ".pif", ".website", ".library-ms", ".searchconnector-ms", ".search-ms", ".theme",
         ".themepack", ".deskthemepack", ".settingcontent-ms", ".appref-ms", ".contact"}
SYSTEM = Path(os.environ.get("SystemRoot", r"C:\Windows"))
POWERSHELL = str(SYSTEM / r"System32\WindowsPowerShell\v1.0\powershell.exe")  # never one from another folder
# Letters that turn the reading direction: "exe.gpj" could be shown as "jpg.exe" and the other way round.
TURNING = dict.fromkeys([0x200E, 0x200F, 0x061C, *range(0x202A, 0x202F), *range(0x2066, 0x206A)])
NAMES = threading.Lock()


# --- Names and files ---------------------------------------------------------------------------------------------

def safe_name(name):
    name = name.translate(TURNING).replace("\\", "/").split("/")[-1]
    name = "".join("_" if c in '<>:"|?*' or ord(c) < 32 else c for c in name).strip(" .")
    stem, ext = os.path.splitext(name)
    ports = (f"{p}{i}" for p in ("COM", "LPT") for i in range(1, 10))
    if stem.split(".")[0].strip().upper() in {"CON", "PRN", "AUX", "NUL", *ports} or name.lower() == "desktop.ini":
        stem = "_" + stem
    if ext.lower() in (".part", ".delivered") or ext.lower() in TRAPS:  # the first two are used here
        ext += "_"
    return (stem[:150] + ext[:20]).strip(" .") or "file"


def safe_relative(name):
    """A folder arrives as "dir/sub/file". Every part is cleaned; ".." never survives."""
    parts = [p for p in name.replace("\\", "/").split("/") if p not in ("", ".", "..")]
    return [safe_name(p) for p in parts[-10:]] or ["file"]


def free_path(folder, name):
    stem, ext = os.path.splitext(name)
    path, n = folder / name, 1
    while path.exists() or Path(f"{path}.part").exists():
        n += 1
        path = folder / f"{stem} ({n}){ext}"
    return path


def store(folder, name, stream, length):
    """Writes `length` bytes to a free name in `folder`. An unfinished file is removed."""
    folder.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(folder).free - length < SPARE_DISK:
        raise OSError("The disk is almost full")
    # Under one lock, so that a file finishing right now cannot be missed and then replaced.
    with NAMES:
        target = free_path(folder, name)
        part = Path(f"{target}.part")
        file = part.open("xb")
    try:
        with file:
            left = length
            while left:
                # Again every 64 MB, because several files can arrive at once.
                if left != length and not (length - left) % (64 << 20) and shutil.disk_usage(folder).free < SPARE_DISK:
                    raise OSError("The disk is almost full")
                chunk = stream.read(min(left, 1 << 20))
                if not chunk:
                    raise ConnectionError("The transfer stopped early")
                file.write(chunk)
                left -= len(chunk)
        with NAMES:
            part.rename(target)
    except BaseException:
        part.unlink(missing_ok=True)
        raise
    return target


def write_private(path, data):
    """Replaces a file in one step. The folder is in the user's own profile, which other users cannot read."""
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_suffix(".new")
    part.unlink(missing_ok=True)
    with open(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0), 0o600), "wb") as f:
        f.write(data)
    os.replace(part, path)


def move_inbox(folder):
    """From now on, files arrive in a folder "Dropferry" in the chosen one. Always a folder of its own: the window
    shows, and can delete, everything in it. What arrived earlier stays where it is."""
    global INBOX
    folder = Path(folder).resolve()
    if folder.name.lower() != "dropferry":
        folder /= "Dropferry"
    # Programs start by themselves from some folders in there.
    for name in ("APPDATA", "LOCALAPPDATA", "ProgramData", "ProgramFiles", "ProgramFiles(x86)", "SystemRoot"):
        if os.environ.get(name) and folder.is_relative_to(Path(os.environ[name]).resolve()):
            raise OSError("Windows and programs keep their own files there. Choose another folder.")
    folder.mkdir(exist_ok=True)
    trial = folder / f"{secrets.token_hex(8)}.part"
    trial.touch(exist_ok=False)
    trial.unlink()
    save_setting("inbox", str(folder))
    INBOX = folder


# --- Who this PC is ----------------------------------------------------------------------------------------------

def certificate():
    """This PC's own certificate, made on the first start. Returns the file with it and its fingerprint."""
    path = DATA / "identity.pem"
    if not path.exists():
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Dropferry")])
        now = datetime.datetime.now(datetime.timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
                .not_valid_after(now + datetime.timedelta(days=365 * 20)).sign(key, hashes.SHA256()))
        write_private(path, key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                              serialization.NoEncryption())
                      + cert.public_bytes(serialization.Encoding.PEM))
    text = path.read_text(encoding="ascii")
    der = ssl.PEM_cert_to_DER_cert(text[text.index("-----BEGIN CERTIFICATE-----"):])
    return path, encode(hashlib.sha256(der).digest())


def encode(data):
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def hosts():
    """Where phones can find this PC, the most likely address first."""
    found = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))  # sends nothing; it only picks the network card in use
            found.append(s.getsockname()[0])
    except OSError:
        pass
    if os.name == "nt":  # elsewhere (only in tests) this can take half a minute
        try:
            found += [a[4][0] for a in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)]
        except OSError:
            pass
    good = [a for a in dict.fromkeys(found) if allowed(a) and not a.startswith(("127.", "169.254."))]
    name = socket.gethostname().split(".")[0]
    if name.isascii() and name.replace("-", "").isalnum():
        good.insert(1, f"{name.lower()}.local")  # still right after the router hands out a new address
    return good[:6]


def allowed(address):
    try:
        return any(ipaddress.ip_address(address) in n for n in NETWORKS)
    except ValueError:
        return False


# --- Paired devices ----------------------------------------------------------------------------------------------

class Devices:
    def __init__(self):
        self.lock = threading.Lock()
        self.path = DATA / "devices.json"
        try:
            self.known = json.loads(self.path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            self.known = {}

    def save(self):
        write_private(self.path, json.dumps(self.known, ensure_ascii=False).encode())

    def add(self, name):
        key, new = secrets.token_urlsafe(32), secrets.token_hex(8)
        with self.lock:
            taken = {d["name"] for d in self.known.values()}
            unique, n = name, 1
            while unique in taken:
                n += 1
                unique = f"{name} ({n})"
            self.known[new] = {"name": unique, "key": hashlib.sha256(key.encode()).hexdigest(), "added": int(time.time())}
            self.save()
        return f"{new}.{key}"

    def check(self, credential):
        """The id of the device this key belongs to, or None."""
        device, _, key = (credential or "").partition(".")
        with self.lock:
            known = self.known.get(device)
        given = hashlib.sha256(key.encode("utf-8", "replace")).hexdigest()
        return device if known and secrets.compare_digest(given, known["key"]) else None

    def remove(self, device):
        with self.lock:
            if self.known.pop(device, None) is None:
                return
            self.save()
        shutil.rmtree(box(device), ignore_errors=True)

    def has(self, device):
        with self.lock:
            return device in self.known

    def list(self):
        with self.lock:
            return [{"id": i, "name": d["name"], "added": d["added"]} for i, d in self.known.items()]


def clean_device_name(name):
    """Shown to the user when they decide, so nothing invisible or endless gets through."""
    return " ".join("".join(c if c.isprintable() else " " for c in str(name)).split())[:40] or "Phone"


def nearby_number(fingerprint, promise, pc_part, phone_part):
    """The six digits on both screens. Pairing.swift does the same."""
    whole = hashlib.sha256(b"dropferry nearby 1\n" + fingerprint.encode() + b"\n" + promise + pc_part + phone_part).digest()
    return f"{int.from_bytes(whole[:8], 'big') % 1_000_000:06}"


class Pairing:
    """At most one open code, and at most one device waiting for an answer."""

    def __init__(self, devices, fingerprint):
        self.devices, self.fingerprint, self.lock = devices, fingerprint, threading.Lock()
        self.code, self.expires, self.pending = None, 0.0, None
        self.talk, self.tries = None, 0  # the phone without a code that spoke last

    def open(self):
        self.close()
        with self.lock:
            self.code, self.expires = secrets.token_urlsafe(16), time.monotonic() + CODE_LIFETIME
            self.tries = 0
            return self.code

    def close(self):
        with self.lock:
            self.code = self.talk = None
            if self.pending:
                self.pending["done"].set()  # no answer means no

    def request(self, code, name, check, address):
        """Waits for the person at the PC. Returns the new device's key, or None."""
        with self.lock:
            if not self.waits() or not secrets.compare_digest(str(code).encode("utf-8", "replace"), self.code.encode()):
                return None
            waiting = self.ask(name, check, address)
        return self.outcome(waiting)

    def start(self, promise, address):
        """A phone without a code: it gives the hash of its random part and gets this PC's part."""
        with self.lock:
            if not self.waits():
                return None
            self.tries += 1
            if self.tries > NEARBY_TRIES:
                self.code = self.talk = None  # somebody is playing; a new window starts afresh
                return None
            self.talk = {"id": secrets.token_urlsafe(16), "promise": promise, "part": secrets.token_bytes(32), "address": address}
            return {"id": self.talk["id"], "part": encode(self.talk["part"])}

    def reveal(self, talk, part, name, address):
        """The phone shows its random part. Now both sides know the number. Then as in request()."""
        with self.lock:
            mine, self.talk = self.talk, None  # one use
            if not (self.waits() and mine and mine["address"] == address
                    and secrets.compare_digest(str(talk).encode("utf-8", "replace"), mine["id"].encode())
                    and secrets.compare_digest(hashlib.sha256(part).digest(), mine["promise"])):
                return None
            waiting = self.ask(name, nearby_number(self.fingerprint, mine["promise"], mine["part"], part), address)
        return self.outcome(waiting)

    def waits(self):
        return self.code and time.monotonic() < self.expires and not self.pending

    def ask(self, name, check, address):
        self.code = self.talk = None  # one use, whatever the answer is
        self.pending = {"id": secrets.token_hex(8), "name": clean_device_name(name), "address": address, "check": check,
                        "yes": False, "done": threading.Event()}
        return self.pending

    def outcome(self, waiting):
        waiting["done"].wait(ANSWER_TIME)
        with self.lock:
            self.pending = None
            yes = waiting["yes"]
        return self.devices.add(waiting["name"]) if yes else None

    def is_open(self, code):
        with self.lock:
            return self.code == code and time.monotonic() < self.expires

    def answer(self, request, yes):
        with self.lock:
            if self.pending and self.pending["id"] == request and not self.pending["done"].is_set():
                self.pending["yes"] = yes
                self.pending["done"].set()
                return True
        return False

    def state(self):
        with self.lock:
            left = max(0, math.ceil(self.expires - time.monotonic())) if self.code else 0
            asking = self.pending and not self.pending["done"].is_set()
            return {"left": left, "asking": {k: self.pending[k] for k in ("id", "name", "address", "check")} if asking else None}


# --- Files waiting for a phone -----------------------------------------------------------------------------------

def box(device):
    return OUTBOX / device


def boxed(device):
    folder = box(device)
    return [p for p in folder.iterdir() if p.is_file() and p.suffix not in (".part", ".delivered")] if folder.is_dir() else []


def tidy():
    now, keep_waiting = time.time(), settings()["keep"] * 24 * 3600
    for folder in OUTBOX.glob("*"):
        for path in boxed(folder.name):
            mark = Path(f"{path}.delivered")
            try:
                if (mark.exists() and now - mark.stat().st_mtime > KEEP_DELIVERED) or now - path.stat().st_mtime > keep_waiting:
                    discard(path)
            except OSError:
                pass  # in use right now; next time


def discard(path):
    with NAMES:
        path.unlink(missing_ok=True)
        Path(f"{path}.delivered").unlink(missing_ok=True)


# --- The server --------------------------------------------------------------------------------------------------

class Phones(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version, sys_version = "Dropferry", ""
    timeout = 60

    def log_message(self, *args):
        pass  # no history, not even in a log

    def reply(self, code, body=b"", kind="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if self.close_connection:
            self.send_header("Connection", "close")  # or the phone would send its next request here
        self.end_headers()
        self.wfile.write(body)

    def reply_json(self, data):
        self.reply(200, json.dumps(data).encode(), "application/json")

    def refuse(self, code, text):
        self.close_connection = True  # the body, if any, was not read
        self.reply(code, text.encode())
        # Closing with unread data can wipe out the answer before the phone reads it, so take in a little more.
        end = time.monotonic() + 2
        self.connection.settimeout(.3)
        try:
            while time.monotonic() < end and self.connection.recv(1 << 16):
                pass
        except OSError:
            pass

    def setup(self):
        super().setup()
        # A stranger gets a few seconds in all, however slowly the bytes drip in.
        self.guard = threading.Timer(STRANGER_TIME, self.cut)
        self.guard.daemon = True
        self.guard.start()

    def cut(self):
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def known(self):
        self.guard.cancel()

    def finish(self):
        self.guard.cancel()
        self.server.forget(self.connection)
        super().finish()

    def enter(self):
        """The path below /v1/ for a paired device; otherwise None after an error."""
        path = urlsplit(self.path).path
        self.device = self.server.app.devices.check(self.headers.get("X-Dropferry-Key"))
        if self.device and path.startswith("/v1/"):
            self.known()
            self.server.remember(self.device, self.connection)
            return path[4:]
        self.refuse(403, "forbidden")
        return None

    def length(self, limit=None):
        text = self.headers.get("Content-Length", "")
        if not (text.isascii() and text.isdigit()) or len(text) > 15 or self.headers.get("Transfer-Encoding"):
            return None
        return None if limit is not None and int(text) > limit else int(text)

    def waiting_file(self, route):
        name = safe_name(unquote(route[5:]))
        return next((p for p in boxed(self.device) if p.name == name), None) if route.startswith("file/") else None

    def do_GET(self):
        route = self.enter()
        if route is None:
            return
        if route == "hello":
            self.reply_json({"name": pc_name(), "hosts": hosts()})
        elif route == "list":
            files = sorted(((p, p.stat()) for p in boxed(self.device)), key=lambda f: f[1].st_mtime, reverse=True)
            self.reply_json([{"name": p.name, "size": s.st_size, "url": "file/" + quote(p.name, safe="")} for p, s in files])
        elif path := self.waiting_file(route):
            with path.open("rb") as f:
                left = os.fstat(f.fileno()).st_size
                self.send_response(200)
                self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
                self.send_header("Content-Length", str(left))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                while left and (chunk := f.read(min(left, 1 << 20))):
                    self.wfile.write(chunk)
                    left -= len(chunk)
            if left:
                self.close_connection = True
            else:
                with NAMES:  # normally the phone says so itself, with DELETE, perhaps before this line
                    if path.exists():
                        Path(f"{path}.delivered").touch()
        else:
            self.reply(404, b"not found")

    def do_PUT(self):
        route = self.enter()
        if route is None:
            return
        length = self.length()
        if not route.startswith("upload/") or length is None:
            return self.refuse(400, "bad request")
        *folders, name = safe_relative(unquote(route[7:]))
        try:
            target = store(INBOX.joinpath(*folders), name, self.rfile, length)
        except OSError as error:
            return self.refuse(507 if "disk" in str(error) else 500, "The PC could not save the file")
        if target.suffix.lower() not in UNMARKED and os.name == "nt":
            Path(f"{target}:Zone.Identifier").write_text("[ZoneTransfer]\nZoneId=3\n")
        self.server.app.arrived(target.name)
        self.reply(201, target.name.encode())

    def do_POST(self):
        if self.path == "/pair":
            return self.pair()
        if self.path in ("/nearby/start", "/nearby/reveal"):
            return self.nearby(self.path == "/nearby/start")
        route = self.enter()
        if route is None:
            return
        length = self.length(100_000)
        if length is None:
            return self.refuse(400, "bad request")
        body = self.rfile.read(length)
        if route == "text":
            allowed = settings()["clipboard"]
            if allowed:
                self.server.app.clipboard(body.decode("utf-8", "replace"))
            self.server.app.on_text(allowed)
            self.reply(200 if allowed else 409, b"ok" if allowed else b"turned off on the PC")
        elif route == "unpair":
            self.close_connection = True
            self.reply(200, b"ok")
            self.server.app.disconnect(self.device)
        else:
            self.reply(404, b"not found")

    def pair(self):
        length = self.length(2000)
        if length is None:
            return self.refuse(400, "bad request")
        try:
            wanted = json.loads(self.rfile.read(length))
            code, name, check = wanted["code"], wanted["name"], str(wanted["check"])
        except (ValueError, KeyError, TypeError, RecursionError):
            return self.refuse(400, "bad request")
        # The phone shows this number too. If somebody else photographed the code, the numbers differ.
        if not (len(check) == 3 and check.isascii() and check.isdigit()):
            return self.refuse(400, "bad request")
        self.known()
        self.welcome(self.server.app.pairing.request(code, name, check, self.client_address[0]))

    def nearby(self, first):
        length = self.length(2000)
        if length is None:
            return self.refuse(400, "bad request")
        try:
            wanted = json.loads(self.rfile.read(length))
            part = base64.urlsafe_b64decode(wanted["promise" if first else "part"] + "=")
            talk, name = ("", "") if first else (wanted["id"], wanted["name"])
        except (ValueError, KeyError, TypeError, RecursionError):
            return self.refuse(400, "bad request")
        if len(part) != 32:
            return self.refuse(400, "bad request")
        pairing, address = self.server.app.pairing, self.client_address[0]
        if first:
            answer = pairing.start(part, address)
            return self.reply_json(answer) if answer else self.refuse(403, "not waiting")
        self.known()
        self.welcome(pairing.reveal(talk, part, name, address))

    def welcome(self, key):
        if key:
            self.reply_json({"key": key, "name": pc_name()})
        else:
            self.refuse(403, "refused")

    def do_DELETE(self):
        route = self.enter()
        if route is None:
            return
        path = self.waiting_file(route)
        if not path:
            return self.reply(404, b"not found")
        discard(path)  # a copy; the original is wherever it was
        self.reply(200, b"ok")


class PhoneServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = os.name != "nt"  # on Windows it would let another program take the port

    def __init__(self, address, app, pem):
        self.app, self.open, self.count_lock = app, {}, threading.Lock()
        self.connected = {}  # connection: device
        self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.tls.minimum_version = ssl.TLSVersion.TLSv1_2
        self.tls.load_cert_chain(pem)
        super().__init__(address, Phones)

    def remember(self, device, connection):
        with self.count_lock:
            self.connected[connection] = device
        if not self.app.devices.has(device):  # removed at this very moment
            self.cut_off(device)

    def forget(self, connection):
        with self.count_lock:
            self.connected.pop(connection, None)

    def cut_off(self, device):
        """Also stops a transfer that is still running."""
        with self.count_lock:
            mine = [c for c, d in self.connected.items() if d == device]
        for connection in mine:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def server_bind(self):
        # HTTPServer would also look up this PC's full name here, which nobody needs and which can take half a minute.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "Dropferry", self.server_address[1]

    def verify_request(self, request, client):
        return allowed(client[0])

    def process_request(self, request, client):
        with self.count_lock:
            mine = self.open.get(client[0], 0)
            if mine >= CONNECTIONS_PER_ADDRESS or sum(self.open.values()) >= CONNECTIONS:
                full = True
            else:
                full, self.open[client[0]] = False, mine + 1
        if full:
            return self.shutdown_request(request)
        super().process_request(request, client)

    def process_request_thread(self, request, client):
        try:
            super().process_request_thread(request, client)
        finally:
            with self.count_lock:
                self.open[client[0]] -= 1
                if not self.open[client[0]]:
                    del self.open[client[0]]

    def finish_request(self, request, client):
        # The handshake happens here, in the thread, so a silent visitor does not hold up everybody else.
        request.settimeout(10)
        with self.tls.wrap_socket(request, server_side=True) as secure:
            self.RequestHandlerClass(secure, client, self)

    def handle_error(self, request, client):
        pass  # broken connections and strangers that do not speak TLS


class App:
    """Everything the phone server and the window share."""

    def __init__(self, on_arrival=lambda names: None, on_text=lambda allowed: None):
        global INBOX
        self.on_text = on_text
        for folder in (DATA, OUTBOX):
            folder.mkdir(parents=True, exist_ok=True)
        try:
            INBOX.mkdir(parents=True, exist_ok=True)
        except OSError:  # on a drive that is not connected right now
            INBOX = DOWNLOADS
            INBOX.mkdir(parents=True, exist_ok=True)
        pem, self.fingerprint = certificate()
        self.devices = Devices()
        self.pairing = Pairing(self.devices, self.fingerprint)
        self.server = PhoneServer(("0.0.0.0", PORT), self, pem)
        self.seen, self.seen_lock = None, threading.Lock()
        self.on_arrival, self.names, self.timer, self.lock = on_arrival, [], None, threading.Lock()

    def start(self):
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        threading.Thread(target=self.keep_tidy, daemon=True).start()

    @staticmethod
    def keep_tidy():
        while True:
            tidy()
            time.sleep(600)

    def disconnect(self, device):
        self.devices.remove(device)
        self.server.cut_off(device)

    def disconnect_all(self):
        self.pairing.close()
        for device in self.devices.list():
            self.disconnect(device["id"])

    def pairing_link(self):
        code, where = self.pairing.open(), hosts()
        threading.Thread(target=self.be_seen, args=(code, where), daemon=True).start()
        return "dropferry://pair?" + urlencode({"v": 1, "h": ",".join(where), "p": self.server.server_port,
                                                "f": self.fingerprint, "c": code}, safe=",")

    def be_seen(self, code, where):
        """In the list of phones nearby for as long as this code is open, and not a moment longer."""
        with self.seen_lock:  # after an earlier code's announcement is gone
            shown = nearby.Announcement(pc_name(), self.server.server_port, where)
            try:
                if self.pairing.is_open(code) and shown.start():
                    self.seen = shown.name
                    while self.pairing.is_open(code):
                        time.sleep(.3)
            finally:
                self.seen = None
                shown.stop()

    def arrived(self, name):
        """One message for a whole batch, not one per file."""
        with self.lock:
            self.names.append(name)
            if self.timer:
                self.timer.cancel()
            self.timer = threading.Timer(2, self.announce)
            self.timer.daemon = True
            self.timer.start()

    def announce(self):
        with self.lock:
            names, self.names = self.names, []
        if names:
            self.on_arrival(names)

    @staticmethod
    def clipboard(text):
        if os.name == "nt":
            subprocess.run([POWERSHELL, "-NoProfile", "-Command",
                            "[Console]::InputEncoding=[Text.Encoding]::UTF8; Set-Clipboard -Value ([Console]::In.ReadToEnd())"],
                           input=text.encode("utf-8"), creationflags=NO_WINDOW, check=True)
