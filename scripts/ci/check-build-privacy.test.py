#!/usr/bin/env python3
"""Regression checks for Kyro's isolated Personal/Public build contract."""
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
project = (ROOT / "iosApp/project.yml").read_text()
info_plist = (ROOT / "iosApp/iosApp/Info.plist").read_text()
telemetry = (ROOT / "iosApp/iosApp/LiveTV/LiveTVTelemetry.swift").read_text()
views = (ROOT / "iosApp/iosApp/LiveTV/LiveTVViews.swift").read_text()
fastlane = (ROOT / "fastlane/Fastfile").read_text()
public_package = (ROOT / "scripts/package-ios-public.sh").read_text()
personal_package = (ROOT / "scripts/package-ios-personal.sh").read_text()
workflow = (ROOT / ".github/workflows/cloud-unsigned-ipa.yml").read_text()

assert 'KYRO_PUBLIC_BUILD' in project and 'KYRO_PERSONAL_BUILD' in project
assert 'config: Public' in project and 'config: Personal' in project
assert 'Public: Signing/Silo.xcconfig' in project
assert 'Personal: Signing/Silo.xcconfig' in project
public_config = project.split("    Public:", 1)[1].split("    Personal:", 1)[0]
assert 'NorthsideTelemetryOrigin' not in public_config
assert 'NORTHSIDE_TELEMETRY_ORIGIN: ""' in project.split("        Public:", 2)[-1].split("        Personal:", 1)[0]
assert 'NORTHSIDE_TELEMETRY_ORIGIN: "$(NORTHSIDE_TELEMETRY_ORIGIN)"' not in project
assert 'KYRO_BUILD_VARIANT: Public' in project and 'KYRO_BUILD_VARIANT: Personal' in project
assert '<key>KyroBuildVariant</key>\n\t<string>$(KYRO_BUILD_VARIANT)</string>' in info_plist
assert '<key>NorthsideTelemetryOrigin</key>\n\t<string>$(NORTHSIDE_TELEMETRY_ORIGIN)</string>' in info_plist
assert 'NORTHSIDE_TELEMETRY_ORIGIN' in project
assert telemetry.startswith('// Northside monitoring is a personal-build capability only.')
assert '#if KYRO_PERSONAL_BUILD' in telemetry and '#else\nimport Foundation\nstruct LiveTVTelemetryMetrics' in telemetry
assert 'NorthsideTelemetryOrigin' in telemetry
assert '#if KYRO_PERSONAL_BUILD' in views
assert 'scheme: "Kyro X Public"' in fastlane and 'scheme: "Kyro X Personal"' in fastlane
assert 'if ENV["CI"] == "true"' in fastlane
assert 'scripts/ci/check-public-ipa.py' in public_package
assert 'gitleaks git' in public_package
assert 'iosApp/artifacts/personal' in personal_package
assert 'scripts/ci/check-public-ipa.py' in workflow
assert 'SCHEME=Kyro X Public' in workflow and 'CONFIGURATION=Public' in workflow

ignored = subprocess.run(
    ["git", "check-ignore", "iosApp/Signing/Personal.local.xcconfig", "iosApp/artifacts/personal/test.ipa"],
    cwd=ROOT, text=True, capture_output=True, check=True,
)
assert len(ignored.stdout.splitlines()) == 2, ignored.stdout

print("PASS: Personal/Public configs, compile guards, package split, CI gate, and ignored personal files")
