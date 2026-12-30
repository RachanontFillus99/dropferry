"""python -m unittest test_lan   (runs on its own port and in a temporary folder)"""
import base64
import hashlib
import http.client
import io
import json
import os
import shutil
import socket
import ssl
import tempfile
import threading
import time
import unittest
from pathlib import Path
from urllib.parse import parse_qs, quote, urlsplit

TEMP = Path(tempfile.mkdtemp())
os.environ.update(DROPFERRY_DATA=str(TEMP / "data"), DROPFERRY_INBOX=str(TEMP / "inbox"), DROPFERRY_PORT="0")
import lan  # noqa: E402

app = lan.App()
app.start()
PORT = app.server.server_port


def tearDownModule():
    app.server.shutdown()
    app.server.server_close()
    shutil.rmtree(TEMP, ignore_errors=True)


def call(method, path, body=None, headers=None, raw_length=None):
    context = ssl.create_default_context()
    context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
    link = http.client.HTTPSConnection("127.0.0.1", PORT, context=context, timeout=20)
    try:
        headers = dict(headers or {})
        if raw_length is not None:
            headers["Content-Length"] = raw_length
        link.request(method, path, body, headers)
        answer = link.getresponse()
        return answer.status, answer.read()
    finally:
        link.close()


def code():
    return parse_qs(urlsplit(app.pairing_link()).query)["c"][0]


def pair(given, name="Phone", yes=True, answer=True):
    """What a phone gets, with someone at the PC pressing a button."""
    result = []
    phone = threading.Thread(target=lambda: result.append(call("POST", "/pair", json.dumps({"code": given, "name": name, "check": "427"}))))
    phone.start()
    for _ in range(40):
        asking = app.pairing.state()["asking"]
        if asking or not phone.is_alive():
            break
        time.sleep(.05)
    if asking and answer:
        app.pairing.answer(asking["id"], yes)
    phone.join(20)
    return (*result[0], asking)


def paired(name="Phone"):
    status, body, _ = pair(code(), name)
    assert status == 200, (status, body)
    key = json.loads(body)["key"]
    return key.split(".")[0], {"X-Dropferry-Key": key}


def start(part=b"x" * 32):
    status, body = call("POST", "/nearby/start", json.dumps({"promise": lan.encode(hashlib.sha256(part).digest())}))
    return status, json.loads(body) if status == 200 else None


def reveal(talk, part, name="Phone"):
    return call("POST", "/nearby/reveal", json.dumps({"id": talk, "part": lan.encode(part), "name": name}))


def nearby_pair(name, yes):
    """Status, key, the number on the PC and the number on the phone."""
    part, result = os.urandom(32), []
    _, talk = start(part)
    number = lan.nearby_number(app.fingerprint, hashlib.sha256(part).digest(), base64.urlsafe_b64decode(talk["part"] + "="), part)
    phone = threading.Thread(target=lambda: result.append(reveal(talk["id"], part, name)))
    phone.start()
    asking = None
    while phone.is_alive() and not (asking := app.pairing.state()["asking"]):
        time.sleep(.05)
    app.pairing.answer(asking["id"], yes)
    phone.join(20)
    status, body = result[0]
    return status, json.loads(body)["key"] if status == 200 else None, asking["check"], number


def announced(seconds):
    """Asks the network for Dropferry PCs, as a phone does, and returns the raw answers about this one."""
    question = b"\0\0\0\0\0\1\0\0\0\0\0\0" + b"\x0a_dropferry\x04_tcp\x05local\0" + b"\0\x0c\x80\1"
    found, end = b"", time.monotonic() + seconds
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(.5)
        s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(next(h for h in lan.hosts() if h[0].isdigit())))
        while time.monotonic() < end and not found:
            s.sendto(question, ("224.0.0.251", 5353))
            try:
                answer = s.recv(9000)
                found = answer if b"_dropferry" in answer and answer[6:8] != b"\0\0" else b""
            except OSError:
                pass
    return found


class Tests(unittest.TestCase):
    def test_pairing(self):
        good = code()
        self.assertEqual(pair("wrong")[0], 403)
        status, body, asking = pair(good, "Fillus\u202e\n iPhone" + "x" * 99)
        self.assertEqual(status, 200)
        self.assertEqual(asking["check"], "427", "the PC shows the phone's number")
        self.assertEqual(asking["name"], ("Fillus iPhone" + "x" * 99)[:40])
        self.assertEqual(pair(good)[0], 403, "a code works once")
        self.assertEqual(pair(code(), yes=False)[0], 403, "the PC said no")
        used = code()
        self.assertEqual(pair(used, yes=False)[0], 403)
        self.assertEqual(pair(used)[0], 403, "a refused code stays used")
        old = code()
        app.pairing.expires = time.monotonic() - 1
        self.assertEqual(pair(old)[0], 403, "expired")
        replaced = code()
        code()
        self.assertEqual(pair(replaced)[0], 403, "a newer code replaces the old one")
        app.pairing.close()
        self.assertEqual(pair(None)[0], 403, "no code open")
        for bad in (b"", b"[]", b"1", b"{", b'{"code":1}', b'{"code":"x","name":"x"}', b'{"code":"x","name":"x","check":"12"}',
                    b'{"code":"x","name":"x","check":"<b>"}', b"[" * 1900):
            self.assertEqual(call("POST", "/pair", bad)[0], 400)

    def test_closing_the_code_means_no(self):
        given, result = code(), []
        phone = threading.Thread(target=lambda: result.append(pair(given, answer=False)[0]))
        phone.start()
        while not app.pairing.state()["asking"]:
            time.sleep(.02)
        app.pairing.close()
        phone.join(10)
        self.assertEqual(result, [403])

    def test_two_phones_race_for_one_code(self):
        given, result = code(), []
        phones = [threading.Thread(target=lambda: result.append(call("POST", "/pair", json.dumps({"code": given, "name": "x", "check": "427"}))[0]))
                  for _ in range(6)]
        for p in phones:
            p.start()
        while not app.pairing.state()["asking"]:
            time.sleep(.02)
        time.sleep(.3)
        app.pairing.answer(app.pairing.state()["asking"]["id"], True)
        for p in phones:
            p.join(20)
        self.assertEqual(sorted(result), [200] + [403] * 5)

    def test_only_paired_devices(self):
        device, me = paired()
        self.assertEqual(call("GET", "/v1/hello", headers=me)[0], 200)
        key = me["X-Dropferry-Key"]
        for bad in ({}, {"X-Dropferry-Key": ""}, {"X-Dropferry-Key": device + "."}, {"X-Dropferry-Key": key[:-1]},
                    {"X-Dropferry-Key": "x" + key}, {"X-Dropferry-Key": "é.é"}):
            for method, path in (("GET", "/v1/hello"), ("GET", "/v1/list"), ("PUT", "/v1/upload/a.txt"),
                                 ("POST", "/v1/text"), ("DELETE", "/v1/file/a"), ("GET", "/"), ("POST", "/v1/unpair")):
                self.assertEqual(call(method, path, b"" if method in ("PUT", "POST") else None, bad)[0], 403)
        self.assertNotIn(key.split(".")[1], (lan.DATA / "devices.json").read_text())
        app.devices.remove(device)
        self.assertEqual(call("GET", "/v1/hello", headers=me)[0], 403, "removed on the PC")
        _, me = paired()
        self.assertEqual(call("POST", "/v1/unpair", b"", me)[0], 200)
        self.assertEqual(call("GET", "/v1/hello", headers=me)[0], 403, "removed on the phone")

    def test_devices_do_not_see_each_other(self):
        (one, me), (_, you) = paired("one"), paired("two")
        lan.box(one).mkdir(parents=True)
        (lan.box(one) / "secret.txt").write_text("for one")
        self.assertEqual([f["name"] for f in json.loads(call("GET", "/v1/list", headers=me)[1])], ["secret.txt"])
        self.assertEqual(json.loads(call("GET", "/v1/list", headers=you)[1]), [])
        for path in ("file/secret.txt", f"file/..%2F{one}%2Fsecret.txt", f"file/../{one}/secret.txt", "file/..%5C..%5Cdevices.json",
                     "file/", "file/.", "file/..", "file/%00"):
            for method in ("GET", "DELETE"):
                self.assertEqual(call(method, "/v1/" + path, headers=you)[0], 404, path)
        self.assertEqual(call("GET", "/v1/file/secret.txt", headers=me), (200, b"for one"))
        lan.tidy()
        self.assertTrue((lan.box(one) / "secret.txt").exists(), "kept for a while, in case the phone lost it")
        old = time.time() - lan.KEEP_DELIVERED - 5
        for _ in range(50):  # the server notes it just after the phone has the last byte
            if (lan.box(one) / "secret.txt.delivered").exists():
                break
            time.sleep(.1)
        os.utime(lan.box(one) / "secret.txt.delivered", (old, old))
        lan.tidy()
        self.assertEqual(list(lan.box(one).iterdir()), [])
        (lan.box(one) / "late.txt").write_text("x")
        old = time.time() - lan.settings()["keep"] * 86400 - 5
        os.utime(lan.box(one) / "late.txt", (old, old))
        lan.tidy()
        self.assertEqual(list(lan.box(one).iterdir()), [])
        (lan.box(one) / "gone.txt").write_text("x")
        self.assertEqual(call("DELETE", "/v1/file/gone.txt", headers=me)[0], 200)
        (lan.box(one) / "left.txt").write_text("x")
        app.devices.remove(one)
        self.assertFalse(lan.box(one).exists(), "its files go with it")

    def test_nearby(self):
        app.pairing.close()
        self.assertEqual(start()[0], 403, "nobody at the PC wants to connect")
        code()
        status, key, shown, number = nearby_pair("iPad", yes=True)
        self.assertEqual((status, shown), (200, number), "both screens show the same number")
        self.assertEqual(call("GET", "/v1/list", headers={"X-Dropferry-Key": key})[0], 200)
        self.assertEqual(start()[0], 403, "one device for each time the window opens")
        code()
        self.assertEqual(nearby_pair("iPad", yes=False)[0], 403, "the PC said no")

    def test_nearby_cheating(self):
        code()
        mine = os.urandom(32)
        _, talk = start(mine)
        self.assertEqual(reveal(talk["id"], os.urandom(32))[0], 403, "another part than promised")
        self.assertEqual(reveal(talk["id"], mine)[0], 403, "a talk ends with the first mistake")
        _, talk = start(mine)
        self.assertEqual(reveal("wrong", mine)[0], 403)
        for body in (b"", b"[]", b"{}", b'{"promise":1}', b'{"promise":"AAAA"}', b'{"promise":"\xff"}', b'{"promise":null}'):
            for path in ("/nearby/start", "/nearby/reveal"):
                self.assertEqual(call("POST", path, body)[0], 400, body)
        while start()[0] == 200:
            pass
        self.assertEqual(app.pairing.state()["left"], 0, "after a few tries the window closes")
        self.assertIsNone(app.pairing.state()["asking"])
        code()
        tries = 0
        while start()[0] == 200:
            tries += 1
        self.assertEqual(tries, lan.NEARBY_TRIES)

    def test_nearby_somebody_in_between(self):
        """Passes everything on between a phone and this PC, with a certificate of its own."""
        code()
        phone, own, fake = os.urandom(32), os.urandom(32), lan.encode(os.urandom(32))
        _, talk = start(own)  # with the PC, as if it were the phone
        pc_part = base64.urlsafe_b64decode(talk["part"] + "=")
        on_pc = lan.nearby_number(app.fingerprint, hashlib.sha256(own).digest(), pc_part, own)
        on_phone = lan.nearby_number(fake, hashlib.sha256(phone).digest(), pc_part, phone)
        self.assertNotEqual(on_pc, on_phone)
        # Even passing on the phone's own promise and part does not help: the certificate is in the number too.
        self.assertNotEqual(lan.nearby_number(app.fingerprint, hashlib.sha256(phone).digest(), pc_part, phone), on_phone)

    def test_number_like_the_phone(self):
        """The same example is in CoreTests.swift."""
        self.assertEqual(lan.nearby_number("A" * 43, bytes(range(32)), b"\1" * 32, b"\2" * 32), "730270")

    @unittest.skipUnless(os.name == "nt", "Windows announces it")
    def test_seen_nearby(self):
        app.pairing.close()
        self.assertEqual(announced(2), b"")
        code()
        for _ in range(60):
            if app.seen:
                break
            time.sleep(.1)
        self.assertTrue(app.seen)
        answer = announced(8)
        self.assertIn(b"_dropferry", answer)
        self.assertIn(b"p=" + str(PORT).encode(), answer)
        app.pairing.close()
        for _ in range(80):
            if not app.seen:
                break
            time.sleep(.1)
        time.sleep(1.5)
        self.assertEqual(announced(2), b"", "gone with the window")

    def test_fetched_and_deleted_at_once(self):
        """The phone deletes the moment it has the last byte. Nothing may stay behind, not even the name."""
        device, me = paired()
        file = lan.store(lan.box(device), "quick.txt", io.BytesIO(b"x"), 1)
        with lan.NAMES:  # the server has sent everything, but not yet noted that the phone has it
            self.assertEqual(call("GET", "/v1/file/quick.txt", headers=me)[0], 200)
            time.sleep(.2)
            file.unlink()
        time.sleep(.2)
        self.assertEqual(list(lan.box(device).iterdir()), [])

    def test_upload(self):
        _, me = paired()
        def put(name, data=b"x", **more):
            return call("PUT", "/v1/upload/" + name, data, me, **more)
        self.assertEqual(put(quote("ทริป/วันแรก/โน้ต?.txt"), "สวัสดี".encode())[0], 201)
        self.assertEqual((lan.INBOX / "ทริป/วันแรก/โน้ต_.txt").read_text(encoding="utf-8"), "สวัสดี")
        for name in ("../../evil.txt", "..%2F..%2Fevil.txt", "..%5C..%5Cevil.txt", "%2Fetc%2Fevil.txt", "C:%5CWindows%5Cevil.txt", "a/../../evil.txt"):
            self.assertEqual(put(name)[0], 201)
        inside = {p.resolve() for p in lan.INBOX.rglob("*")}
        self.assertEqual({p.resolve() for p in TEMP.rglob("*evil*")} - inside, set())
        self.assertEqual(put("CON.txt")[1], b"_CON.txt")
        self.assertEqual(put("Desktop.ini")[1], b"_Desktop.ini")
        self.assertEqual(put("same.txt")[1], b"same.txt")
        self.assertEqual(put("same.txt", b"new")[1], b"same (2).txt", "nothing is overwritten")
        self.assertEqual(put("huge.bin", b"", raw_length="99999999999999")[0], 507)
        for length in ("-1", "abc", "1" * 30, "+5"):
            self.assertEqual(put("bad.bin", b"", raw_length=length)[0], 400)
        self.assertEqual(call("PUT", "/v1/upload/bad.bin", iter([b"x"]), me)[0], 400, "chunked")
        self.assertEqual(call("POST", "/v1/text", b"x" * 100_001, me)[0], 400)
        self.assertEqual(call("POST", "/v1/text", b"hello", me)[0], 200)
        real, got = lan.App.clipboard, []
        lan.App.clipboard = staticmethod(got.append)
        try:
            lan.change_setting("clipboard", False)
            self.assertEqual(call("POST", "/v1/text", b"no", me)[0], 409)
            lan.change_setting("clipboard", True)
            self.assertEqual(call("POST", "/v1/text", b"yes", me)[0], 200)
        finally:
            lan.App.clipboard = staticmethod(real)
        self.assertEqual(got, ["yes"])

    def test_disconnect_all(self):
        keys = [paired()[1], paired()[1]]
        app.pairing.open()
        app.disconnect_all()
        self.assertEqual(app.devices.list(), [])
        self.assertEqual(app.pairing.state()["left"], 0, "a code on the screen stops working too")
        for key in keys:
            self.assertEqual(call("GET", "/v1/hello", headers=key)[0], 403)

    def test_disconnect_stops_a_running_transfer(self):
        device, me = paired()
        context = ssl.create_default_context()
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        with context.wrap_socket(socket.create_connection(("127.0.0.1", PORT), timeout=10)) as s:
            s.sendall(f"PUT /v1/upload/running.bin HTTP/1.1\r\nHost: x\r\nContent-Length: 9000000\r\n"
                      f"X-Dropferry-Key: {me['X-Dropferry-Key']}\r\n\r\nabc".encode())
            for _ in range(50):
                if list(lan.INBOX.glob("running*")):
                    break
                time.sleep(.1)
            self.assertTrue(list(lan.INBOX.glob("running*")))
            app.disconnect(device)
            # Windows wakes a waiting connection only when more data comes, so the phone goes on sending.
            for _ in range(50):
                if not list(lan.INBOX.glob("running*")):
                    break
                try:
                    s.sendall(b"x" * 1000)
                except OSError:
                    pass
                time.sleep(.1)
            self.assertEqual(list(lan.INBOX.glob("running*")), [])
        self.assertEqual(call("GET", "/v1/list", headers=me)[0], 403)
        self.assertEqual(app.server.connected, {})

    def test_files_that_act_when_shown(self):
        """Explorer reads these by itself, and a .library-ms can make it sign in to a stranger's computer."""
        _, me = paired()
        for name in ("a.library-ms", "b.LNK", "c.url", "d.scf", "e.searchConnector-ms", "f.lnk.", "g.url "):
            saved = call("PUT", "/v1/upload/" + quote(name), b"x", me)[1].decode()
            self.assertNotIn(Path(saved).suffix.lower(), lan.TRAPS, name)
        if os.name == "nt":  # marked as coming from elsewhere, so that Office and Windows are careful
            for name, marked in (("m.docx", True), ("m.zip", True), ("m.exe", True), ("m.pdf", True), ("m.jpg", False)):
                call("PUT", "/v1/upload/" + name, b"x", me)
                self.assertEqual(os.path.exists(f"{lan.INBOX / name}:Zone.Identifier"), marked, name)

    def test_broken_upload_leaves_nothing(self):
        _, me = paired()
        context = ssl.create_default_context()
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        with context.wrap_socket(socket.create_connection(("127.0.0.1", PORT))) as s:
            s.sendall(f"PUT /v1/upload/half.bin HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n"
                      f"X-Dropferry-Key: {me['X-Dropferry-Key']}\r\n\r\nabc".encode())
        time.sleep(.5)
        self.assertEqual(list(lan.INBOX.glob("half*")), [])

    def test_same_name_at_the_same_time(self):
        _, me = paired()
        for turn in range(10):
            threads = [threading.Thread(target=call, args=("PUT", f"/v1/upload/race{turn}.txt", str(n) * 5000, me)) for n in range(8)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            got = sorted(p.read_text()[0] for p in lan.INBOX.glob(f"race{turn}*"))
            self.assertEqual(got, list("01234567"))

    def test_network(self):
        for good in ("192.168.1.7", "10.0.0.2", "172.20.1.1", "100.100.1.1"):
            self.assertTrue(lan.allowed(good))
        for bad in ("8.8.8.8", "172.32.0.1", "100.128.0.1", "", "x"):
            self.assertFalse(lan.allowed(bad))
        plain = http.client.HTTPConnection("127.0.0.1", PORT, timeout=5)
        with self.assertRaises((OSError, http.client.HTTPException)):  # no unencrypted way in
            plain.request("GET", "/v1/hello")
            plain.getresponse()
        old = ssl.create_default_context()
        old.check_hostname, old.verify_mode = False, ssl.CERT_NONE
        der = None
        with old.wrap_socket(socket.create_connection(("127.0.0.1", PORT))) as s:
            der = s.getpeercert(True)
            self.assertIn(s.version(), ("TLSv1.2", "TLSv1.3"))
        import hashlib
        self.assertEqual(lan.encode(hashlib.sha256(der).digest()), app.fingerprint)
        if os.name != "nt":
            self.assertEqual((lan.DATA / "identity.pem").stat().st_mode & 0o77, 0)

    def test_refusal_says_it_closes(self):
        context = ssl.create_default_context()
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        with context.wrap_socket(socket.create_connection(("127.0.0.1", PORT))) as s:
            s.sendall(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n")
            self.assertIn(b"\r\nConnection: close\r\n", s.recv(4096))

    def test_holes_found_in_other_apps(self):
        """What LocalSend had to repair: CVE-2025-27142 (paths) is in test_upload; the rest is here, in
        test_silent_visitors (too many connections) and in the Mac test (somebody pretending to be the PC)."""
        _, me = paired()
        # CVE-2026-155347: a file name that becomes a command. It has to stay one plain name.
        for name in ('$(calc).txt', '`calc`.txt', '"&calc&".txt', "';calc;'.txt", "a,b.txt", "%PATH%.txt", "--help.txt"):
            status, saved = call("PUT", "/v1/upload/" + quote(name, safe=""), b"x", me)
            self.assertEqual(status, 201)
            self.assertNotIn(b'"', saved)
            self.assertTrue((lan.INBOX / saved.decode()).is_file())
        # Names that look like something else
        self.assertEqual(lan.safe_name("holiday\u202egpj.exe"), "holidaygpj.exe")
        self.assertEqual(lan.safe_name("a.txt:hidden.exe"), "a.txt_hidden.exe")
        self.assertEqual(lan.safe_name("a.delivered"), "a.delivered_")
        for ext in ("exe", "scr", "lnk", "url", "msc", "scf", "hta", "xll", "docm", "appinstaller", "html", "svg", "rdp", ""):
            self.assertNotIn("." + ext, lan.HARMLESS)
        # Endless requests from strangers are cut off before they use memory.
        for path, limit in (("/pair", 2001), ("/v1/text", 10**12)):
            self.assertIn(call("POST", path, b"", raw_length=str(limit))[0], (400, 403))

    def test_slow_stranger_is_cut_off(self):
        old, lan.STRANGER_TIME = lan.STRANGER_TIME, 1
        try:
            context = ssl.create_default_context()
            context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
            began = time.time()
            with context.wrap_socket(socket.create_connection(("127.0.0.1", PORT))) as s:
                with self.assertRaises(OSError):
                    s.sendall(b"GET / HTTP/1.1\r\n")
                    while time.time() - began < 8:
                        s.sendall(b"X-A: b\r\n")
                        time.sleep(.1)
            self.assertLess(time.time() - began, 5)
            _, me = paired()  # a known device may take its time
            with context.wrap_socket(socket.create_connection(("127.0.0.1", PORT))) as s:
                s.sendall(f"PUT /v1/upload/slow.txt HTTP/1.1\r\nContent-Length: 4\r\nX-Dropferry-Key: {me['X-Dropferry-Key']}\r\n\r\n".encode())
                for _ in range(4):
                    time.sleep(.5)
                    s.sendall(b"x")
                self.assertIn(b" 201 ", s.recv(4096))
        finally:
            lan.STRANGER_TIME = old

    def test_silent_visitors_do_not_block(self):
        quiet = [socket.create_connection(("127.0.0.1", PORT)) for _ in range(lan.CONNECTIONS_PER_ADDRESS - 2)]
        try:
            began = time.time()
            self.assertEqual(call("GET", "/v1/hello")[0], 403)
            self.assertLess(time.time() - began, 3)
            quiet += [socket.create_connection(("127.0.0.1", PORT)) for _ in range(20)]
            time.sleep(.3)
            self.assertLessEqual(sum(app.server.open.values()), lan.CONNECTIONS_PER_ADDRESS)
        finally:
            for s in quiet:
                s.close()
        time.sleep(.5)
        self.assertEqual(call("GET", "/v1/hello")[0], 403, "free again afterwards")


if __name__ == "__main__":
    unittest.main()
