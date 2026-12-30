"""python -m unittest test_app   (the window's server, in a temporary folder)"""
import http.client
import json
import os
import re
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from xml.etree import ElementTree

TEMP = Path(tempfile.mkdtemp())
os.environ.update(DROPFERRY_DATA=str(TEMP / "data"), DROPFERRY_INBOX=str(TEMP / "inbox"), DROPFERRY_PORT="0")
import app  # noqa: E402
import lan  # noqa: E402


class Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Not from lan.INBOX's first value: another test file in the same run may have set it already.
        lan.INBOX.mkdir(parents=True, exist_ok=True)
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        cls.server.daemon_threads = True
        app.Handler.host = f"127.0.0.1:{cls.server.server_port}"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        shutil.rmtree(TEMP, ignore_errors=True)

    def ask(self, method, path, body=None, headers=()):
        link = http.client.HTTPConnection(app.Handler.host, timeout=20)
        link.request(method, f"/{app.Handler.token}/{path}", body, {"X-Dropferry": "1", **dict(headers)})
        return link, link.getresponse()

    def test_data_folder(self):
        self.assertEqual(lan.PACKAGE, "")
        self.assertEqual(lan.data_folder("", Path("x")), Path("x/DropferryApp"))
        self.assertEqual(lan.data_folder("A.B_c", Path("x")), Path("x/Packages/A.B_c/LocalCache/Local/DropferryApp"))

    def test_toast(self):
        """Both kinds of notification are XML that Windows can read."""
        sent, old = [], (app.subprocess.Popen, lan.PACKAGE)
        app.subprocess.Popen = lambda command, **_: sent.append(command[-1])
        try:
            lan.PACKAGE = "A.B_c"
            app.show_toast("hello")
            lan.PACKAGE = ""
            app.show_toast("hello")
        except ValueError:  # as_uri() without a drive letter, away from Windows
            self.assertNotEqual(os.name, "nt")
        finally:
            app.subprocess.Popen, lan.PACKAGE = old
        for script in sent:
            ElementTree.fromstring(script.split("LoadXml('")[1].split("')")[0])
        self.assertIn("'A.B_c!Dropferry'", sent[0])
        if len(sent) == 2:
            self.assertIn("'Dropferry.PC'", sent[1])

    def test_offer(self):
        """"Send to" in Explorer: files and folders for every connected device."""
        for device in lan.Devices().list():
            lan.Devices().remove(device["id"])
        place = TEMP / "ส่ง me"
        (place / "sub").mkdir(parents=True)
        (place / "one.txt").write_text("1")
        (place / "sub" / "two.txt").write_text("2")
        with self.assertRaises(OSError):
            app.offer([place])  # nobody is connected
        devices = lan.Devices()
        devices.add("A")
        devices.add("B")
        self.assertEqual(app.offer([place, place / "one.txt"]), 3)
        for device in devices.list():
            self.assertEqual(sorted(p.name for p in lan.boxed(device["id"])), ["one.txt", "ส่ง me - one.txt", "ส่ง me - sub - two.txt"])
        with self.assertRaises(OSError):
            app.offer([place / "missing"])
        for device in devices.list():
            devices.remove(device["id"])

    def test_inbox(self):
        old, home, before = lan.INBOX, TEMP / "somewhere", dict(os.environ)
        home.mkdir()
        os.environ.pop("LOCALAPPDATA", None)  # on Windows the test folder itself is in there
        try:
            lan.move_inbox(home)
            self.assertEqual(lan.INBOX, home.resolve() / "Dropferry")
            self.assertEqual(lan.chosen_inbox(), lan.INBOX)
            lan.move_inbox(lan.INBOX)  # not one inside the other
            self.assertEqual(lan.INBOX, home.resolve() / "Dropferry")
            self.assertEqual(list(lan.INBOX.iterdir()), [])
            os.environ["ProgramData"] = str(TEMP / "system")
            (TEMP / "system/deep").mkdir(parents=True)
            with self.assertRaises(OSError):
                lan.move_inbox(TEMP / "system/deep")
            for bad in ("{}", "[]", '{"inbox": 3}', '{"inbox": "relative"}', "?"):
                lan.SETTINGS.write_text(bad)
                self.assertEqual(lan.chosen_inbox(), lan.DOWNLOADS, bad)
        finally:
            os.environ.clear()
            os.environ.update(before)
            lan.INBOX = old
            lan.SETTINGS.unlink(missing_ok=True)

    def test_settings(self):
        def change(key, value):
            return self.ask("POST", "setting", json.dumps([key, value]).encode())[1].status
        try:
            self.assertEqual(lan.settings()["keep"], 7)
            for key, value in (("theme", "dark"), ("language", "th"), ("motion", False), ("notify", False), ("keep", 30), ("name", " Fillus\n PC ")):
                self.assertEqual(change(key, value), 200, key)
            self.assertEqual(lan.pc_name(), "Fillus PC")
            page = self.ask("GET", "")[1].read().decode()
            self.assertIn('<html lang="th" data-theme="dark" data-motion="0">', page)
            self.assertIn("ตั้งค่า", page)
            for key, value in (("theme", "pink"), ("theme", '"><script>'), ("motion", 1), ("keep", True), ("keep", 9999), ("inbox", "/"), ("x", 1), ([], 1), ("name", 3)):
                self.assertEqual(change(key, value), 400, (key, value))
            self.assertEqual(self.ask("POST", "setting", b"3")[1].status, 400)
            self.assertEqual(lan.settings()["keep"], 30)
            sent, old = [], app.show_toast
            app.show_toast = sent.append
            app.notify(["a.txt"])
            app.notify_text(True)
            app.show_toast = old
            self.assertEqual(len(sent), 1, "only the clipboard is always announced")
            self.assertEqual(change("name", ""), 200)
            self.assertEqual(lan.pc_name(), lan.socket.gethostname())
        finally:
            lan.SETTINGS.unlink(missing_ok=True)

    def test_words(self):
        """Every text of the window and of say("…") has a translation, with as many values as the English one."""
        words = app.table("nb")
        for english, others in __import__("words").WORDS.items():
            for other in others:
                self.assertTrue(other)
                self.assertEqual(english.count("{}"), other.count("{}"), english)
        page = (app.APP / "app.html").read_text(encoding="utf-8")
        body, script = page[page.index("<body>"):].split("<script", 1)
        seen = {t.strip() for t in re.findall(r">([^<>]+)<", re.sub(r"<svg.*?</svg>", "", body, flags=re.S))}
        seen |= set(re.findall(r'(?:aria-label|placeholder|alt|title)="([^"]+)"', body))
        seen |= set(re.findall(r"say\('([^']+)'", script)) | set(re.findall(r'say\("([^"]+)"', (app.APP / "app.py").read_text(encoding="utf-8")))
        self.assertEqual({t for t in seen if t and t not in words}, {"Dropferry", "✕", "English", "Norsk", "ไทย", "?"} & seen)

    @unittest.skipUnless(os.name == "nt", "the icon next to the clock")
    def test_tray(self):
        clicked = threading.Event()
        icon = app.tray.Tray(app.APP / "dropferry.ico", "test", [(lambda: "Open", clicked.set)])
        icon.start()
        self.assertTrue(icon.ready.wait(5))
        self.assertTrue(icon.window)
        icon.user.PostMessageW(icon.window, app.tray.CLICKED, 1, app.tray.LEFT_UP)
        self.assertTrue(clicked.wait(5))
        icon.stop()
        time.sleep(.5)
        self.assertIsNone(icon.window)

    def test_view(self):
        data = os.urandom(2_500_000)
        (lan.INBOX / "clip.mp4").write_bytes(data)
        self.assertEqual(self.ask("GET", "view/clip.mp4")[1].read(), data)
        link, answer = self.ask("GET", "view/clip.mp4", headers={"Range": "bytes=1000000-2300000"})
        self.assertEqual((answer.status, answer.read()), (206, data[1000000:2300001]))

    def test_many(self):
        names = ["one.pdf", "to ' $(x);.txt", "ภาพ 3.png", "keep.txt"]
        for name in names:
            (lan.INBOX / name).write_text(name, encoding="utf-8")
        for bad in (b"", b"{}", b"3", b"[]", b"[3]", b'["../data/devices.json"]', json.dumps(["one.pdf", "gone.pdf"]).encode()):
            self.assertIn(self.ask("POST", "many/recycle", bad)[1].status, (400, 409), bad)
        self.assertTrue(all((lan.INBOX / n).exists() for n in names))
        if os.name != "nt":
            return
        body = json.dumps(names[:3])
        self.assertEqual(self.ask("POST", "many/copy", body)[1].status, 200)
        listed = subprocess.run(["powershell", "-NoProfile", "-Command", "[Console]::OutputEncoding=[Text.Encoding]::UTF8; "
                                 "(Get-Clipboard -Format FileDropList).Name"], capture_output=True).stdout.decode().split("\r\n")
        self.assertEqual([n for n in listed if n], names[:3])
        self.assertEqual(self.ask("POST", "many/recycle", body)[1].status, 200)
        self.assertEqual([n for n in names if (lan.INBOX / n).exists()], ["keep.txt"])

    def test_delete_while_playing(self):
        """The window has asked for a video and does not read on, like a paused player."""
        clip = lan.INBOX / "paused.mp4"
        with clip.open("wb") as f:
            f.truncate(60_000_000)
        link, answer = self.ask("GET", "view/paused.mp4")
        answer.read(1000)
        time.sleep(.5)  # until the connection is full
        if os.name == "nt":
            _, deleted = self.ask("POST", "recycle", "paused.mp4")
            self.assertEqual((deleted.status, deleted.read()), (200, b"ok"))
            self.assertFalse(clip.exists())
        else:
            held = [os.readlink(f"/proc/self/fd/{f}") for f in os.listdir("/proc/self/fd") if os.path.exists(f"/proc/self/fd/{f}")]
            self.assertNotIn(str(clip.resolve()), held)
        link.close()


if __name__ == "__main__":
    unittest.main()
