"""For the build: a real Dropferry PC server that says yes to every device and has one file ready for it.
Usage: ci_pc.py <work folder>. Writes a fresh pairing link to <work folder>/link whenever that file is gone."""
import os
import shutil
import sys
import time
from pathlib import Path

work = Path(sys.argv[1]).resolve()
work.mkdir(parents=True, exist_ok=True)
os.environ.update(DROPFERRY_DATA=str(work / "data"), DROPFERRY_INBOX=str(work / "inbox"), DROPFERRY_CODE_SECONDS="600")
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "pc"))
import lan  # noqa: E402

app, link, greeted = lan.App(), work / "link", set()
app.start()
while True:
    if not link.exists():
        (work / "new").write_text(app.pairing_link())
        os.replace(work / "new", link)
    asking = app.pairing.state()["asking"]
    if asking:
        (work / "check").write_text(asking["check"])
        app.pairing.answer(asking["id"], True)
    for device in app.devices.list():
        if device["id"] not in greeted:
            greeted.add(device["id"])
            ready = work / "ready"
            ready.mkdir()
            (ready / "For the phone.txt").write_text("welcome aboard")
            if device["name"].startswith("iP"):  # the app itself, which puts it in Photos
                shutil.copy(Path(lan.__file__).with_name("dropferry.png"), ready / "Ferry.png")
            ready.rename(lan.box(device["id"]))  # both at the same moment
    time.sleep(.1)
