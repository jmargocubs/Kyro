#!/usr/bin/env python3
import pathlib
import plistlib
import subprocess
import tempfile
import zipfile

root = pathlib.Path(__file__).resolve().parents[2]
checker = root / "scripts/ci/check-public-ipa.py"
info = plistlib.dumps({"KyroBuildVariant": "Public", "CFBundleIdentifier": "com.example.kyro"})
with tempfile.TemporaryDirectory() as temp:
    temp = pathlib.Path(temp)
    clean = temp / "clean.ipa"
    with zipfile.ZipFile(clean, "w") as archive:
        archive.writestr("Payload/App.app/Info.plist", info)
        archive.writestr("Payload/App.app/App", b"public client")
        # Nested resource and framework bundles have their own Info.plists;
        # neither may be mistaken for another host application.
        archive.writestr("Payload/App.app/Resources/Fixtures.bundle/Info.plist", plistlib.dumps({"Name": "fixture"}))
        archive.writestr("Payload/App.app/Frameworks/Media.framework/Info.plist", plistlib.dumps({"Name": "media"}))
    subprocess.run(["python3", str(checker), str(clean)], check=True)
    private = temp / "private.ipa"
    with zipfile.ZipFile(private, "w") as archive:
        archive.writestr("Payload/App.app/Info.plist", info)
        archive.writestr("Payload/App.app/App", b"northsideTelemetry")
    result = subprocess.run(["python3", str(checker), str(private)], capture_output=True)
    assert result.returncode != 0, "personal marker must fail public package check"
    mislabeled = temp / "personal.ipa"
    with zipfile.ZipFile(mislabeled, "w") as archive:
        archive.writestr("Payload/App.app/Info.plist", plistlib.dumps({"KyroBuildVariant": "Personal"}))
        archive.writestr("Payload/App.app/App", b"no obvious marker")
    result = subprocess.run(["python3", str(checker), str(mislabeled)], capture_output=True)
    assert result.returncode != 0, "Personal build identity must fail the public package check"
    # Empty origin is not enough: the Personal key name itself is a marker.
    stamped = temp / "stamped-empty-origin.ipa"
    with zipfile.ZipFile(stamped, "w") as archive:
        archive.writestr(
            "Payload/App.app/Info.plist",
            plistlib.dumps({
                "KyroBuildVariant": "Public",
                "NorthsideTelemetryOrigin": "",
                "CFBundleIdentifier": "com.example.kyro",
            }),
        )
        archive.writestr("Payload/App.app/App", b"public client")
    result = subprocess.run(["python3", str(checker), str(stamped)], capture_output=True)
    assert result.returncode != 0, "NorthsideTelemetryOrigin key name must fail public package check"
print("PASS: public IPA scanner accepts clean packages and rejects personal markers")
