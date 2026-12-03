#!/usr/bin/env python3
"""Fail closed if the Public archive could register stable Kyro identifiers."""
from pathlib import Path
import plistlib
import subprocess
import sys

app, build = Path(sys.argv[1]), sys.argv[2]
bundle = "com.cubbiestream.kyro.labs"
namespace = "com.cubbiestream.kyrolabs"


def info(path):
    return plistlib.loads((path / "Info.plist").read_bytes())


def require(ok, description):
    if not ok:
        raise SystemExit(f"Labs verification failed: {description}")


def unsigned(path):
    require(not (path / "embedded.mobileprovision").exists(), f"provisioning profile in {path.name}")
    require(not (path / "_CodeSignature").exists(), f"code signature in {path.name}")
    status = subprocess.run(["codesign", "-d", str(path)], capture_output=True, text=True)
    require(status.returncode != 0 and "not signed at all" in status.stderr,
            f"expected unsigned bundle: {path.name}")


host = info(app)
require(host.get("CFBundleIdentifier") == bundle, "host bundle ID")
require(host.get("CFBundleDisplayName") == "Kyro Labs", "display name")
require(host.get("KyroInstallationClass") == "Labs", "host installation class")
require(host.get("CFBundleVersion") == build and host.get("CFBundleShortVersionString") == f"1.0.{build}", "version")
require(host.get("MinimumOSVersion") == "18.0", "minimum iOS")
require(host.get("KyroBuildVariant") == "Public" and "NorthsideTelemetryOrigin" not in host, "Public variant only")
schemes = [scheme for entry in host.get("CFBundleURLTypes", []) for scheme in entry.get("CFBundleURLSchemes", [])]
require(schemes == ["kyrolabs"], "host URL schemes")
keys = host.get("SiloKeychainAccessGroup", "")
require(keys == f"{namespace}.shared" or keys.endswith(f".{namespace}.shared"), "host Keychain suffix")
expected_tasks = {f"{namespace}.{task}-refresh" for task in ("downloads", "podcasts", "notifications")}
require(set(host.get("BGTaskSchedulerPermittedIdentifiers", [])) ==
        expected_tasks | {f"{bundle}.downloads.continued.*"}, "background task identifiers")
unsigned(app)
extensions = {}
for path in (app / "PlugIns").glob("*.appex"):
    config = info(path)
    identifier = config.get("CFBundleIdentifier")
    require(identifier not in extensions, "duplicate extension ID")
    require(not config.get("CFBundleURLTypes"), f"extension URL schemes: {path.name}")
    require(config.get("KyroInstallationClass") == "Labs", f"installation class: {path.name}")
    require(config.get("CFBundleVersion") == build, f"extension build: {path.name}")
    unsigned(path)
    extensions[identifier] = config
require(set(extensions) == {f"{bundle}.{name}" for name in
                            ("NotificationService", "DownloadsActivity", "Widgets")}, "extension bundle IDs")
require(extensions[f"{bundle}.NotificationService"].get("SiloKeychainAccessGroup") == keys,
        "notification service Keychain namespace")
print("PASS: Public-only unsigned Labs host and extensions; exclusive URL, task and Keychain identities.")
