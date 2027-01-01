"""Fills in the App Store page from listing.json, or only shows what is there. It never submits anything.
Usage: fill.py show | fill <build number> | notes (only the notes for the reviewer). Needs KEY_ID, ISSUER_ID and KEY_P8 like the TestFlight upload."""
import base64
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

APP, HERE = "6853738109", Path(__file__).parent
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def token():
    key = serialization.load_pem_private_key(os.environ["KEY_P8"].encode(), None)
    now = int(time.time())
    text = ".".join(b64(json.dumps(part).encode()) for part in (
        {"alg": "ES256", "kid": os.environ["KEY_ID"], "typ": "JWT"},
        {"iss": os.environ["ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}))
    r, s = decode_dss_signature(key.sign(text.encode(), ec.ECDSA(hashes.SHA256())))
    return f"{text}.{b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


TOKEN = token()


def call(method, path, body=None):
    request = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                     data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            text = answer.read()
            return json.loads(text) if text else {}
    except urllib.error.HTTPError as error:
        sys.exit(f"{method} {path}: {error.code} {error.read().decode()[:1500]}")


def get(path):
    return call("GET", path)["data"]


def change(kind, item, attributes=None, **relations):
    data = {"type": kind, "id": item}
    if attributes:
        data["attributes"] = attributes
    if relations:
        data["relationships"] = {name: {"data": {"type": t, "id": i}} for name, (t, i) in relations.items()}
    call("PATCH", f"/v1/{kind}/{item}", {"data": data})


def make(kind, attributes, **relations):
    return call("POST", f"/v1/{kind}", {"data": {"type": kind, "attributes": attributes, "relationships": {
        name: {"data": {"type": t, "id": i}} for name, (t, i) in relations.items()}}})["data"]


def editable(items, field):
    return next((i for i in items if i["attributes"].get(field) in EDITABLE), None)


def english(items):
    return next(i for i in items if i["attributes"]["locale"] == "en-US")


versions = get(f"/v1/apps/{APP}/appStoreVersions?filter[platform]=IOS")
for item in versions:
    print(item["attributes"]["versionString"], item["attributes"]["appVersionState"])
version = editable(versions, "appVersionState")
info = editable(get(f"/v1/apps/{APP}/appInfos"), "state")
if not version or not info:
    print("There is no version that can be edited")
    sys.exit(sys.argv[1] != "show")  # only looking is fine while Apple has it
words = english(get(f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations"))
names = english(get(f"/v1/appInfos/{info['id']}/appInfoLocalizations"))


def show():
    print(json.dumps({"version": version["attributes"], "info": info["attributes"], "names": names["attributes"],
                      "words": words["attributes"]}, indent=1, ensure_ascii=False))
    build = call("GET", f"/v1/appStoreVersions/{version['id']}/build").get("data")
    print("build:", build and build["attributes"]["version"])
    review = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail").get("data")
    # Only whether the contact is there: it is private and this log is kept.
    print("review contact:", {k: bool(v) for k, v in review["attributes"].items()} if review else None)
    print("content rights:", call("GET", f"/v1/apps/{APP}")["data"]["attributes"].get("contentRightsDeclaration"))
    for name, path in (("price", f"/v1/appPriceSchedules/{APP}/manualPrices?include=appPricePoint"),
                       ("countries", f"/v1/apps/{APP}/appAvailabilityV2")):
        try:
            answer = call("GET", path)
            if name == "price":
                print("price:", [i["attributes"].get("customerPrice") for i in answer.get("included", [])])
            else:
                places = get(f"/v2/appAvailabilities/{answer['data']['id']}/territoryAvailabilities?limit=200&include=territory")
                off = [p["relationships"]["territory"]["data"]["id"] for p in places if not p["attributes"]["available"]]
                print("countries:", len(places) - len(off), "not in:", off)
        except SystemExit as error:
            print(name, "not set:", str(error)[:200])
    for group in get(f"/v1/appStoreVersionLocalizations/{words['id']}/appScreenshotSets"):
        for p in get(f"/v1/appScreenshotSets/{group['id']}/appScreenshots"):
            a = p["attributes"]
            print(group["attributes"]["screenshotDisplayType"], a["fileName"], a["assetDeliveryState"])


def fill_notes(listing):
    notes = {"notes": "\n".join(listing["reviewNotes"]), "demoAccountRequired": False}
    review = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail").get("data")
    if review:
        change("appStoreReviewDetails", review["id"], notes)
    else:
        make("appStoreReviewDetails", notes, appStoreVersion=("appStoreVersions", version["id"]))


def fill(number):
    listing = json.loads((HERE / "listing.json").read_text(encoding="utf-8"))
    change("appInfoLocalizations", names["id"], {k: listing[k] for k in ("subtitle", "privacyPolicyUrl")})
    change("appInfos", info["id"], primaryCategory=("appCategories", listing["category"]))
    text = dict(listing["version"], description="\n".join(listing["version"]["description"]))
    change("appStoreVersionLocalizations", words["id"], text)
    build = get(f"/v1/builds?filter[app]={APP}&filter[version]={number}")[0]
    if build["attributes"]["processingState"] != "VALID":
        sys.exit(f"Build {number} is {build['attributes']['processingState']}")
    # MANUAL: after Apple's yes the app waits until it is released by hand.
    change("appStoreVersions", version["id"], {"copyright": listing["copyright"], "releaseType": "MANUAL"},
           build=("builds", build["id"]))
    fill_notes(listing)
    groups = {g["attributes"]["screenshotDisplayType"]: g["id"]
              for g in get(f"/v1/appStoreVersionLocalizations/{words['id']}/appScreenshotSets")}
    for kind, files in listing["pictures"].items():
        group = groups.get(kind) or make("appScreenshotSets", {"screenshotDisplayType": kind},
                                         appStoreVersionLocalization=("appStoreVersionLocalizations", words["id"]))["id"]
        there = {p["attributes"]["sourceFileChecksum"] for p in get(f"/v1/appScreenshotSets/{group}/appScreenshots")}
        for name in files:
            data = (HERE / "pictures" / name).read_bytes()
            check = hashlib.md5(data).hexdigest()
            if check in there:
                continue
            picture = make("appScreenshots", {"fileName": name, "fileSize": len(data)}, appScreenshotSet=("appScreenshotSets", group))
            for step in picture["attributes"]["uploadOperations"]:
                part = data[step["offset"]:step["offset"] + step["length"]]
                urllib.request.urlopen(urllib.request.Request(step["url"], part, {h["name"]: h["value"] for h in step["requestHeaders"]},
                                                              method=step["method"]), timeout=60).close()
            change("appScreenshots", picture["id"], {"uploaded": True, "sourceFileChecksum": check})
            print("sent", name)


if sys.argv[1] == "fill":
    fill(int(sys.argv[2]))
elif sys.argv[1] == "notes":
    fill_notes(json.loads((HERE / "listing.json").read_text(encoding="utf-8")))
else:
    show()
