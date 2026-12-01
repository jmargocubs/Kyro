#!/usr/bin/env python3
"""Fail closed when an IPA contains personal telemetry or private endpoints."""
from __future__ import annotations
import re
import sys
import plistlib
import zipfile

if len(sys.argv) != 2:
    raise SystemExit("usage: check-public-ipa.py <ipa>")
ipa = sys.argv[1]
patterns = {
    "personal integration marker": re.compile(rb"Northside|northsideTelemetry|KYRO_PERSONAL_BUILD", re.I),
    "tailnet/private endpoint": re.compile(rb"[A-Za-z0-9-]+\.tail[a-f0-9]+\.ts\.net", re.I),
    "private endpoint credentials": re.compile(rb"https?://[^\s/@:]+:[^\s/@]+@", re.I),
}
try:
    with zipfile.ZipFile(ipa) as archive:
        bad = archive.testzip()
        if bad:
            raise SystemExit(f"invalid IPA ZIP member: {bad}")
        names = archive.namelist()
        # Resource bundles and embedded frameworks also carry Info.plist files.
        # Only a plist directly inside a top-level Payload/*.app is the host app.
        app_plists = [name for name in names
                      if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if not app_plists:
            raise SystemExit("missing app Info.plist")
        if len(app_plists) != 1:
            raise SystemExit("expected exactly one host app Info.plist")
        try:
            app_info = plistlib.loads(archive.read(app_plists[0]))
        except Exception as error:
            raise SystemExit(f"cannot parse app Info.plist: {error}") from error
        if app_info.get("KyroBuildVariant") != "Public":
            raise SystemExit("IPA is not explicitly marked as a Public build")
        if app_info.get("NorthsideTelemetryOrigin"):
            raise SystemExit("public app Info.plist contains a personal telemetry origin")
        hits = []
        for name in names:
            if name.endswith("/"):
                continue
            data = archive.read(name)
            for label, pattern in patterns.items():
                if pattern.search(data):
                    hits.append((label, name))
        if hits:
            for label, name in hits:
                print(f"FAIL: {label} in {name}", file=sys.stderr)
            raise SystemExit(1)
except (OSError, zipfile.BadZipFile) as error:
    raise SystemExit(f"cannot inspect IPA: {error}")
print("PASS: IPA contains no detected personal integration or private endpoint markers")
