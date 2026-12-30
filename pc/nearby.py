"""Lets phones on the same network see this PC in a list, only while it is waiting to be connected.

Windows announces it itself (DNS-SD, the same as Apple's Bonjour), so this needs no extra package and no opening
in the firewall. What a phone reads here is only a hint about where to knock. It proves nothing: the number that
people compare on both screens does (see Pairing in lan.py).
"""
import ctypes
import os
import shutil
import socket
import subprocess
import threading

KIND = "_dropferry._tcp"
PENDING = 9506  # DNS_REQUEST_PENDING


class Announcement:
    """Shown from start() until stop(). Without a way to announce, nothing happens and the QR code still works."""

    def __init__(self, name, port, hosts):
        self.name = "".join(c for c in name if c.isprintable() and c not in ".\\")[:40] or "PC"
        self.port, self.text, self.stopper = port, {"h": ",".join(hosts)[:200], "p": str(port)}, None

    def start(self):
        try:
            self.stopper = self.windows() if os.name == "nt" else self.mac()
        except (OSError, AttributeError):  # AttributeError: a Windows from before 2017
            self.stopper = None
        return self.stopper is not None

    def stop(self):
        stopper, self.stopper = self.stopper, None
        if stopper:
            stopper()

    def mac(self):
        """Only for the tests on a Mac."""
        if not shutil.which("dns-sd"):
            return None
        tool = subprocess.Popen(["dns-sd", "-R", self.name, KIND, "local", str(self.port), *(f"{k}={v}" for k, v in self.text.items())],
                                stdout=subprocess.DEVNULL)

        def stop():
            tool.terminate()
            tool.wait(5)
        return stop

    def windows(self):
        api = ctypes.WinDLL("dnsapi")
        Done = ctypes.WINFUNCTYPE(None, ctypes.c_ulong, ctypes.c_void_p, ctypes.c_void_p)

        class Request(ctypes.Structure):
            _fields_ = [("version", ctypes.c_ulong), ("interface", ctypes.c_ulong), ("instance", ctypes.c_void_p),
                        ("done", Done), ("context", ctypes.c_void_p), ("credentials", ctypes.c_void_p), ("unicast", ctypes.c_int)]

        api.DnsServiceConstructInstance.restype = ctypes.c_void_p
        api.DnsServiceConstructInstance.argtypes = [ctypes.c_wchar_p, ctypes.c_wchar_p, ctypes.c_void_p, ctypes.c_void_p,
                                                    ctypes.c_ushort, ctypes.c_ushort, ctypes.c_ushort, ctypes.c_ulong,
                                                    ctypes.c_void_p, ctypes.c_void_p]
        api.DnsServiceFreeInstance.argtypes = [ctypes.c_void_p]
        api.DnsServiceRegister.argtypes = api.DnsServiceDeRegister.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        keys, values = ((ctypes.c_wchar_p * len(self.text))(*part) for part in (self.text.keys(), self.text.values()))
        instance = api.DnsServiceConstructInstance(f"{self.name}.{KIND}.local", f"{socket.gethostname()}.local", None, None,
                                                   self.port, 0, 0, len(self.text), keys, values)
        if not instance:
            raise OSError("no announcement")
        state = {"ready": threading.Event()}

        @Done
        def done(status, _, result):
            if result:
                api.DnsServiceFreeInstance(result)
            state["status"] = status
            state["ready"].set()

        request = Request(1, 0, instance, done, None, None, 0)

        def ask(function):
            state["ready"].clear()
            if function(ctypes.byref(request), None) != PENDING:
                return False
            return state["ready"].wait(5) and state["status"] == 0

        def stop():
            if ask(api.DnsServiceDeRegister):
                api.DnsServiceFreeInstance(instance)
            else:
                LEFT.append((request, done, instance))  # Windows may still use them

        if not ask(api.DnsServiceRegister):
            LEFT.append((request, done, instance))
            return None
        return stop


LEFT = []
