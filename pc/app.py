"""Dropferry for the PC. It runs quietly in the background and receives files from paired phones (lan.py).
Starting it again opens the window, which is Edge without its browser parts. The window talks to a second small
server that only this PC can reach.

  app.py                start if needed, and open the window
  app.py --background   start without a window (at login)
  app.py --send FILES   offer files or folders to the phone (from "Send to" in Explorer's menu)
  app.py --quit         stop the one that is running
  app.py --serve        for tests: print the window's address
"""
import ctypes
import errno
import io
import json
import mimetypes
import os
import secrets
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

import lan
import tray
from words import language, say, table

APP = Path(__file__).resolve().parent
RUNNING = lan.DATA / "running.json"
VERSION = "1.1.0"
EDGE = [Path(os.environ.get(v, "")) / r"Microsoft\Edge\Application\msedge.exe" for v in ("ProgramFiles(x86)", "ProgramFiles")]
MAGIC = [(b"\x89PNG", "image/png"), (b"\xff\xd8\xff", "image/jpeg"), (b"GIF8", "image/gif")]
LIMIT = 1000
PAGES = {"help": "https://dropferry.fillus.no/support.html", "privacy": "https://dropferry.fillus.no/privacy.html"}


def media_type(path):
    """From the name, or from the first bytes when the phone sent a file without a useful name."""
    guess = mimetypes.guess_type(path.name)[0]
    if guess:
        return guess
    try:
        with path.open("rb") as f:
            head = f.read(16)
    except OSError:
        return "application/octet-stream"
    for start, kind in MAGIC:
        if head.startswith(start):
            return kind
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return "image/webp"
    return "application/octet-stream"


def showable(kind):
    return kind.startswith(("image/", "video/")) and kind != "image/svg+xml"


types = {}


def describe(path, info, root):
    key = (str(path), info.st_mtime_ns, info.st_size)
    kind = types.get(key) or types.setdefault(key, media_type(path))
    return {"id": path.relative_to(root).as_posix(), "name": path.name, "size": info.st_size,
            "time": info.st_mtime, "type": kind, "program": path.suffix.lower() not in lan.HARMLESS}


def received():
    files, coming = [], []
    for folder, _, names in os.walk(lan.INBOX):
        for name in names:
            path = Path(folder) / name
            try:
                info = path.stat()
            except OSError:
                continue  # renamed or moved while listing
            if path.suffix != ".part":
                files.append((path, info))
            elif time.time() - info.st_mtime < 30:  # older ones are left from a transfer that broke off
                coming.append({"name": path.name[:-5], "size": info.st_size})
    files.sort(key=lambda f: f[1].st_mtime, reverse=True)
    return [describe(p, i, lan.INBOX) for p, i in files[:LIMIT]], coming, len(files)


def waiting(devices):
    found = []
    for device in devices:
        for path in lan.boxed(device["id"]):
            try:
                info = path.stat()
            except OSError:
                continue  # the phone just took it
            found.append({"id": f"{device['id']}/{path.name}", "name": path.name, "size": info.st_size,
                          "time": info.st_mtime, "to": device["name"]})
    return sorted(found, key=lambda f: f["time"], reverse=True)


def inside(root, relative):
    """The file `relative` in `root`, or None if it is missing or points somewhere else."""
    try:
        path = (root / relative).resolve()
        return path if path.is_file() and path.is_relative_to(root.resolve()) else None
    except (OSError, ValueError):
        return None


def recycle(*paths):
    class Operation(ctypes.Structure):
        _fields_ = [("hwnd", ctypes.c_void_p), ("func", ctypes.c_uint), ("source", ctypes.c_void_p),
                    ("target", ctypes.c_wchar_p), ("flags", ctypes.c_ushort), ("aborted", ctypes.c_int),
                    ("names", ctypes.c_void_p), ("title", ctypes.c_wchar_p)]
    # Delete, with: silent, no confirmation, allow undo (= Recycle Bin), no error window.
    # Every path ends in a zero, and the list in another one.
    names = "".join(f"{path}\0" for path in paths)
    source = ctypes.create_unicode_buffer(names, len(names.encode("utf-16-le")) // 2 + 1)
    operation = Operation(None, 3, ctypes.addressof(source), None, 0x4 | 0x10 | 0x40 | 0x400, 0, None, None)
    if ctypes.windll.shell32.SHFileOperationW(ctypes.byref(operation)) or operation.aborted:
        raise OSError("The file was not deleted. Close it in other programs, then try again.")


def copy_file(*paths):
    """The names go in as data, so that they are never parsed as code."""
    script = ("[Console]::InputEncoding=[Text.Encoding]::UTF8; "
              "Set-Clipboard -LiteralPath ([Console]::In.ReadToEnd().Split([char]10))")
    subprocess.run([lan.POWERSHELL, "-NoProfile", "-Command", script], input="\n".join(map(str, paths)).encode("utf-8"),
                   creationflags=lan.NO_WINDOW, check=True)


def show_in_folder(path):
    subprocess.Popen(f'"{lan.SYSTEM / "explorer.exe"}" /select,"{path}"')


def open_file(path):
    if path.suffix.lower() not in lan.HARMLESS:
        show_in_folder(path)
    else:
        os.startfile(path)


choosing = threading.Lock()


def choose_folder():
    """Windows' own window for choosing a folder. The new inbox, or None if the user changed their mind."""
    script = ("[Console]::OutputEncoding=[Text.Encoding]::UTF8; Add-Type -AssemblyName System.Windows.Forms; "
              "$front=New-Object Windows.Forms.Form -Property @{TopMost=$true}; "
              "$ask=New-Object Windows.Forms.FolderBrowserDialog -Property "
              "@{Description=$env:PD_TEXT; SelectedPath=$env:PD_FOLDER}; "
              "if($ask.ShowDialog($front) -eq 'OK'){[Console]::Write($ask.SelectedPath)}")
    if not choosing.acquire(blocking=False):
        raise OSError("The window for choosing a folder is already open.")
    try:
        chosen = subprocess.run([lan.POWERSHELL, "-NoProfile", "-STA", "-Command", script], capture_output=True, check=True,
                                env={**os.environ, "PD_FOLDER": str(lan.INBOX.parent),
                                     "PD_TEXT": say("Where should files from your phone go? Dropferry makes its own folder there.")}, creationflags=lan.NO_WINDOW).stdout
    finally:
        choosing.release()
    chosen = chosen.decode("utf-8").lstrip("\ufeff").strip()
    if not chosen:
        return None
    lan.move_inbox(chosen)
    return lan.INBOX


def links():
    """The Start menu entry that the installer made, and the one that makes Windows start Dropferry at login."""
    menu = Path(os.environ.get("APPDATA", "C:/"), "Microsoft/Windows/Start Menu/Programs")
    return menu / "Dropferry for PC.lnk", menu / "Startup/Dropferry for PC.lnk"


def starts_at_login():
    """True or False, or None when only Windows Settings can change it: in the Store package, or without the installer."""
    if lan.PACKAGE or not getattr(sys, "frozen", False) or not links()[0].exists():
        return None
    if not links()[1].exists():
        return False
    import winreg  # turned off in Windows Settings or the Task Manager?
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder") as key:
            return None if winreg.QueryValueEx(key, links()[1].name)[0][0] & 1 else True
    except (OSError, IndexError, TypeError):
        return True


def start_at_login(yes):
    if starts_at_login() is None:
        raise OSError("Only Windows Settings can change this.")
    if not yes:
        return links()[1].unlink(missing_ok=True)
    script = ("$link=(New-Object -ComObject WScript.Shell).CreateShortcut($env:PD_LINK); $link.TargetPath=$env:PD_PROGRAM; "
              "$link.Arguments='--background'; $link.WorkingDirectory=Split-Path $env:PD_PROGRAM; $link.Save()")
    subprocess.run([lan.POWERSHELL, "-NoProfile", "-Command", script], check=True, creationflags=lan.NO_WINDOW,
                   env={**os.environ, "PD_LINK": str(links()[1]), "PD_PROGRAM": sys.executable})


ACTIONS = {"open": open_file, "folder": show_in_folder, "copy": copy_file, "recycle": recycle}
MANY = {"many/copy": copy_file, "many/recycle": recycle}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    token = secrets.token_urlsafe(24)
    host = ""
    app = None

    def log_message(self, *args):
        pass

    def reply(self, code, body=b"", kind="text/plain; charset=utf-8", headers=()):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        for key, value in (*headers, *(() if any(h[0] == "Cache-Control" for h in headers) else (("Cache-Control", "no-store"),))):
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body)

    def reply_json(self, data):
        self.reply(200, json.dumps(data).encode(), "application/json")

    def refuse(self, code, text):
        self.close_connection = True  # the body, if any, was not read
        self.reply(code, text.encode())

    def route(self):
        parts = urlsplit(self.path).path.split("/", 2)
        # The Host check stops a website that points its own name at this PC.
        if (self.headers.get("Host") == self.host and len(parts) == 3
                and secrets.compare_digest(parts[1].encode(), self.token.encode())):
            return parts[2]
        self.refuse(403, "forbidden")
        return None

    def from_window(self):
        """Another website cannot send this header without being asked first, and nobody answers it."""
        if self.headers.get("X-Dropferry") == "1":
            return True
        self.refuse(403, "forbidden")
        return False

    def do_GET(self):
        route = self.route()
        if route is None:
            return
        if route == "":
            nonce = secrets.token_urlsafe(16)
            chosen, spoken = lan.settings(), language()
            page = (APP / "app.html").read_text(encoding="utf-8").replace("NONCE", nonce)
            page = page.replace('<html lang="en">', f'<html lang="{spoken}" data-theme="{chosen["theme"]}" data-motion="{int(chosen["motion"])}">')
            page = page.replace("WORDS_HERE", json.dumps(table(spoken), ensure_ascii=False))
            policy = (f"default-src 'none'; img-src 'self' blob:; media-src 'self'; connect-src 'self'; "
                      f"style-src 'nonce-{nonce}'; script-src 'nonce-{nonce}'; frame-ancestors 'none'; base-uri 'none'")
            self.reply(200, page.encode(), "text/html; charset=utf-8", [("Content-Security-Policy", policy)])
        elif route == "state":
            files, coming, total = received()
            devices = self.app.devices.list()
            self.reply_json({"files": files, "coming": coming, "total": total, "waiting": waiting(devices),
                             "devices": devices, "pairing": self.app.pairing.state(), "seen": self.app.seen,
                             "inbox": str(lan.INBOX), "version": VERSION, "name": lan.pc_name(),
                             "settings": lan.settings(), "login": starts_at_login(),
                             "address": next(iter(lan.hosts()), "") if self.app.pairing.state()["left"] else ""})
        elif route.startswith("view/"):
            self.view(unquote(route[5:]))
        elif route == "icon":
            self.reply(200, (APP / "dropferry.ico").read_bytes(), "image/x-icon")
        else:
            self.reply(404, b"not found")

    def view(self, name):
        path = inside(lan.INBOX, name)
        kind = media_type(path) if path else ""
        if not showable(kind):
            return self.reply(404, b"not found")
        size = path.stat().st_size
        first, last, code = 0, size - 1, 200
        wanted = self.headers.get("Range", "")
        if wanted.startswith("bytes=") and "," not in wanted:  # video players jump around in the file
            start, _, end = wanted[6:].partition("-")
            try:
                if start:
                    first, last = int(start), min(int(end) if end else last, last)
                else:
                    first = max(size - int(end), 0)
                code = 206
            except ValueError:
                pass
            if first > last:
                return self.reply(416, b"", headers=[("Content-Range", f"bytes */{size}")])
        self.send_response(code)
        self.send_header("Content-Type", "video/mp4" if kind == "video/quicktime" else kind)
        self.send_header("Content-Length", str(last - first + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "private, max-age=3600")
        if code == 206:
            self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
        self.end_headers()
        left = last - first + 1
        try:
            while left > 0:
                # The window reads a video slowly. The file is closed in between, or Windows would refuse to delete it.
                with path.open("rb") as f:
                    f.seek(last + 1 - left)
                    chunk = f.read(min(left, 1 << 20))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)
        except OSError:
            pass  # the picture was scrolled away, or the file deleted
        if left > 0:
            self.close_connection = True

    def do_POST(self):
        route = self.route()
        if route is None or not self.from_window():
            return
        length = self.headers.get("Content-Length", "")
        if not (length.isascii() and length.isdigit()) or len(length) > 9 or int(length) > 2_000_000:
            return self.refuse(400, "bad request")
        name = self.rfile.read(int(length)).decode("utf-8", "replace")
        try:
            if route == "pair":
                return self.reply(200, qr_picture(self.app.pairing_link()), "image/svg+xml")
            if route == "pair/stop":
                self.app.pairing.close()
            elif route in ("pair/yes", "pair/no"):
                if not self.app.pairing.answer(name, route == "pair/yes"):
                    return self.reply(409, b"That device is no longer waiting")
            elif route == "forget":
                self.app.disconnect(name)
            elif route == "forget/all":
                self.app.disconnect_all()
            elif route == "quit":
                leave()
            elif route == "unsend":
                path = inside(lan.OUTBOX, name)
                if path:
                    lan.discard(path)  # a copy
            elif route == "inbox":
                os.startfile(lan.INBOX)
            elif route == "inbox/choose":
                return self.reply(200, str(choose_folder() or "").encode())
            elif route == "setting":
                key, value = json.loads(name)
                if key == "login":
                    start_at_login(value is True)
                else:
                    lan.change_setting(key, value)
            elif route == "setting/login":
                os.startfile("ms-settings:startupapps")
            elif route in PAGES:
                os.startfile(PAGES[route])
            elif route in ACTIONS:
                path = inside(lan.INBOX, name)
                if not path:
                    return self.reply(404, "This file is no longer in the folder".encode())
                ACTIONS[route](path)
            elif route in MANY:
                paths = [inside(lan.INBOX, n) for n in json.loads(name)[:LIMIT]]
                if not paths or None in paths:
                    return self.reply(409, b"Some of these files are no longer in the folder. Nothing was changed.")
                MANY[route](*paths)
            else:
                return self.reply(404, b"not found")
        except (OSError, subprocess.SubprocessError) as error:
            return self.reply(500, str(error).encode())
        except (ValueError, TypeError, KeyError, RecursionError):
            return self.reply(400, b"bad request")
        self.reply(200, b"ok")

    def do_PUT(self):
        """A file dropped in the window: a copy goes to the outbox, where the phone finds it."""
        route = self.route()
        if route is None or not self.from_window():
            return
        length = self.headers.get("Content-Length", "")
        if not route.startswith("send/") or not (length.isascii() and length.isdigit()) or len(length) > 15:
            return self.refuse(400, "bad request")
        wanted = parse_qs(urlsplit(self.path).query).get("to", [""])[0]
        targets = [d["id"] for d in self.app.devices.list() if wanted in ("", d["id"])]
        if not targets:
            return self.refuse(409, "Connect a phone first.")
        # The phone shows a flat list, so a folder stays in the file name.
        name = lan.safe_name(" - ".join(lan.safe_relative(unquote(route[5:]))))
        try:
            first = lan.store(lan.box(targets[0]), name, self.rfile, int(length))
            for other in targets[1:]:
                with first.open("rb") as f:
                    lan.store(lan.box(other), name, f, int(length))
        except OSError as error:
            return self.refuse(500, str(error))
        self.reply(201, first.name.encode())


def qr_picture(text):
    import qrcode
    from qrcode.image.svg import SvgPathImage
    picture = io.BytesIO()
    qrcode.make(text, image_factory=SvgPathImage, border=3).save(picture)
    return picture.getvalue()


def notify(names):
    if lan.settings()["notify"]:
        show_toast(say("{} arrived", names[0]) if len(names) == 1 else say("{} files arrived", len(names)))


def notify_text(allowed):
    """So that nobody's clipboard changes without them knowing."""
    show_toast(say("Text from your phone is on the clipboard") if allowed else say("Text from your phone was refused. You can allow it in Settings"))


def show_toast(text):
    """A Windows notification. The text goes through an env var so it is never parsed as code."""
    if lan.PACKAGE:  # Windows knows its name and icon, and starts it for this kind of link (store/AppxManifest.xml)
        sender, link, icon = f"{lan.PACKAGE}!Dropferry", "dropferry-pc:open", ""
    else:
        sender = "Dropferry.PC"
        link = links()[0].as_uri()
        icon = '<image placement="appLogoOverride" src="' + (APP / "dropferry.png").as_uri() + '"/>'
    script = (
        "[void][Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime];"
        "[void][Windows.Data.Xml.Dom.XmlDocument,Windows.Data.Xml.Dom,ContentType=WindowsRuntime];"
        "$x=New-Object Windows.Data.Xml.Dom.XmlDocument;"
        "$x.LoadXml('<toast activationType=\"protocol\" launch=\"" + link + "\"><visual>"
        "<binding template=\"ToastGeneric\"><text></text>" + icon + "</binding></visual></toast>');"
        "[void]$x.SelectSingleNode('//text').AppendChild($x.CreateTextNode($env:PD_TEXT));"
        "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('" + sender + "')"
        ".Show((New-Object Windows.UI.Notifications.ToastNotification $x))"
    )
    subprocess.Popen([lan.POWERSHELL, "-NoProfile", "-WindowStyle", "Hidden", "-Command", script],
                     env={**os.environ, "PD_TEXT": text[:200]}, creationflags=lan.NO_WINDOW)


def windows():
    """The open Dropferry windows."""
    user = ctypes.windll.user32
    found = []

    @ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
    def check(window, _):
        title, kind = ctypes.create_unicode_buffer(100), ctypes.create_unicode_buffer(100)
        user.GetWindowTextW(ctypes.c_void_p(window), title, 100)
        user.GetClassNameW(ctypes.c_void_p(window), kind, 100)
        if title.value == "Dropferry for PC" and kind.value.startswith("Chrome_WidgetWin") and user.IsWindowVisible(ctypes.c_void_p(window)):
            found.append(window)
        return 1
    user.EnumWindows(check, None)
    return [ctypes.c_void_p(window) for window in found]


def focus_window():
    """Brings the open Dropferry window to the front. False if there is none."""
    user = ctypes.windll.user32
    for window in windows():
        if user.IsIconic(window):
            user.ShowWindow(window, 9)
        user.SetForegroundWindow(window)
        return True
    return False


def offer(paths):
    """Copies files and folders to the outbox of every connected device. Returns how many, or raises OSError."""
    devices = [d["id"] for d in lan.Devices().list()]
    if not devices:
        raise OSError("Connect a phone first.")
    found = []
    for path in map(Path, paths):
        path = path.absolute()
        if path.is_file():
            found.append((path.name, path))
        for folder, _, names in os.walk(path):  # nothing for a file; links to other folders are not followed
            for name in names:
                file = Path(folder) / name
                if file.is_file() and not file.is_symlink():
                    found.append((" - ".join((path.name, *file.relative_to(path).parts)), file))
                if len(found) > LIMIT:
                    raise OSError(say("That is more than {} files. Make a zip file of them first.", LIMIT))
    if not found:
        raise OSError("There are no files in there.")
    for name, file in found:
        for device in devices:
            with file.open("rb") as f:
                lan.store(lan.box(device), lan.safe_name(name), f, os.fstat(f.fileno()).st_size)
    return len(found)


def send(paths):
    """From Explorer's menu, in a process of its own. The one in the background hands the files over."""
    if not running():
        subprocess.Popen([*([sys.executable] if getattr(sys, "frozen", False) else [sys.executable, __file__]), "--background"])
    try:
        count = offer(paths)
    except OSError as error:
        return message(say("Not sent. {}", say(str(error))))
    show_toast(say("{} ready. Get it in Dropferry on your phone", say("1 file") if count == 1 else say("{} files", count)))


icon = None


def leave():
    RUNNING.unlink(missing_ok=True)
    if icon:
        icon.stop()
    threading.Timer(.3, lambda: os._exit(0)).start()


def running():
    """The address of the window server of the Dropferry that is already running, or None."""
    try:
        url = json.loads(RUNNING.read_text(encoding="utf-8"))["url"]
        urllib.request.urlopen(url + "icon", timeout=2).close()
        return url
    except (OSError, ValueError, KeyError):
        return None


def stop_running():
    """For the installer, before it replaces or removes the files."""
    url = running()
    if not url:
        return
    urllib.request.urlopen(urllib.request.Request(url + "quit", b"", {"X-Dropferry": "1"}), timeout=5).close()
    for _ in range(50):
        if not running():
            return
        time.sleep(.1)


def show_window(url, fresh=False):
    """`fresh`: Dropferry has only just started, so a window that is still open belongs to one that was stopped."""
    if fresh:
        for window in windows():
            ctypes.windll.user32.PostMessageW(window, 0x10, 0, 0)  # close
    elif focus_window():
        return
    edge = next((e for e in EDGE if e.is_file()), None)
    if not edge:
        return message(say("Dropferry needs Microsoft Edge for its window."))
    # Its own profile keeps it apart from the browser.
    subprocess.Popen([edge, f"--app={url}", f"--user-data-dir={lan.DATA / 'window'}", "--window-size=1180,800",
                      "--no-first-run", "--no-default-browser-check", "--disable-background-mode",
                      "--disable-extensions", "--disable-sync"])


def message(text):
    ctypes.windll.user32.MessageBoxW(None, text, "Dropferry", 0x10)


def main():
    global icon
    if "--send" in sys.argv:
        return send(sys.argv[sys.argv.index("--send") + 1:])
    only_serve = "--serve" in sys.argv
    # The Store cannot pass arguments at login, so there it is a second copy of the program with this name.
    quiet = only_serve or "--background" in sys.argv or Path(sys.executable).stem == "DropferryStart"
    if "--quit" in sys.argv:
        return stop_running()
    url = None if only_serve else running()
    if url:
        return None if quiet else show_window(url)
    try:
        app = lan.App() if only_serve else lan.App(on_arrival=notify, on_text=notify_text)
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            error = "It is already running in a way that this window cannot reach, or another program uses its place. Restart the PC and try again."
            if lan.PACKAGE:
                error += " If you also installed Dropferry from the website, remove that one in Windows Settings."
        return print(error) if quiet else message(say("Dropferry could not start. {}", error))
    app.start()
    window_server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    window_server.daemon_threads = True
    Handler.app, Handler.host = app, f"127.0.0.1:{window_server.server_port}"
    url = f"http://{Handler.host}/{Handler.token}/"
    lan.write_private(RUNNING, json.dumps({"url": url}).encode())
    if not only_serve:
        icon = tray.Tray(APP / "dropferry.ico", "Dropferry",
                         [(lambda: say("Open Dropferry"), lambda: show_window(url)), (lambda: say("Open the folder"), lambda: os.startfile(lan.INBOX)),
                          (lambda: say("Quit"), leave)])
        icon.start()
    if only_serve:
        print(url, flush=True)
    elif not quiet:
        show_window(url, fresh=True)
    window_server.serve_forever()


if __name__ == "__main__":
    main()
