"""Update source.json with optimistic concurrency; never replace another app."""
import base64
import json
import os
import subprocess
import sys
from datetime import date
from pathlib import Path

repo = "jmargocubs/feather-apps"
endpoint = f"repos/{repo}/contents/source.json"
bundle = "com.cubbiestream.kyro.tvos.rooms"
version = os.environ["VERSION"]
build = os.environ["BUILD"]
filename = f"Kyro-X-Rooms-TV-{version}-{build}-unsigned-arm64.ipa"
tag = f"kyro-tvos-rooms-v{version}-build{build}"
url = f"https://github.com/jmargocubs/Kyro/releases/download/{tag}/{filename}"


def gh(*args, payload=None):
    return json.loads(subprocess.check_output(["gh", "api", *args], input=payload, text=True))


response = gh(endpoint + "?ref=main")
catalog = json.loads(base64.b64decode(response["content"]))
apps = catalog["apps"]
matches = [app for app in apps if app["bundleIdentifier"] == bundle]
if len(matches) > 1 or any(not app["name"].startswith("Kyro X Rooms TV") for app in matches):
    raise SystemExit("Catalog identity collision")
stable, = [app for app in apps if app["bundleIdentifier"] == "com.cubbiestream.kyro.tvos"]
size = (Path("dist") / filename).stat().st_size
release = {"version": version, "buildVersion": build, "date": date.today().isoformat(),
           "downloadURL": url, "size": size, "minOSVersion": "26.0"}
app = matches[0] if matches else {
    "bundleIdentifier": bundle, "developerName": stable["developerName"],
    "iconURL": stable["iconURL"], "subtitle": "Experimental Apple TV layout",
    "localizedDescription": "Separate experimental Kyro X app for Apple TV.", "versions": [],
}
if any(int(item["buildVersion"]) >= int(build) for item in app["versions"]):
    raise SystemExit("Rooms TV build must increase")
if "--check" in sys.argv:
    print("Separate Rooms TV catalog identity verified")
    sys.exit(0)
app.update(name=f"Kyro X Rooms TV — Build {build}", size=size)
app["versions"].insert(0, release)
if not matches:
    apps.append(app)
content = base64.b64encode((json.dumps(catalog, ensure_ascii=False, indent=2) + "\n").encode()).decode()
gh(endpoint, "--method", "PUT", "--input", "-", payload=json.dumps({
    "branch": "main", "message": f"Publish Kyro X Rooms TV build {build}",
    "sha": response["sha"], "content": content,
}))
live = gh(endpoint + "?ref=main")
verified, = [item for item in json.loads(base64.b64decode(live["content"]))["apps"]
             if item["bundleIdentifier"] == bundle]
if verified["versions"][0] != release:
    raise SystemExit("Rooms TV catalog write not verified")
print(url)
