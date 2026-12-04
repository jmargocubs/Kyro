"""Fail closed if the archive is not the dedicated unsigned Marquee TV app."""
import plistlib
import re
import sys
from pathlib import PurePosixPath
from zipfile import ZipFile

ipa, version, build = sys.argv[1:]
bundle = "com.cubbiestream.kyro.tvos.marquee"
root = "Payload/SiloTV.app/"
extension = root + "PlugIns/SiloTVTopShelf.appex/"


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


with ZipFile(ipa) as archive:
    names = archive.namelist()
    require(len(set(names)) == len(names) and archive.testzip() is None, "Invalid ZIP")
    for name in names:
        path = PurePosixPath(name)
        require(not path.is_absolute() and ".." not in path.parts and "\\" not in name,
                "Unsafe ZIP path")
        require(name == "Payload/" or name.startswith(root), "Unexpected package content")
        # Pinned vendor frameworks carry public CodeResources manifests.
        # The main app and extension must still be unsigned.
        vendor_manifest = re.fullmatch(re.escape(root) +
            r"Frameworks/(?:AetherLib\w+|DTSX)\.framework/_CodeSignature/(?:CodeResources)?", name)
        require(("_CodeSignature" not in path.parts or vendor_manifest)
                and path.suffix.lower() not in {".p12", ".p8", ".pem", ".key", ".cer", ".mobileprovision"}
                and not path.name.startswith((".env", "Local.xcconfig")),
                f"Unexpected signing or credential file: {name}")
    for folder, expected, binary in ((root, bundle, "SiloTV"),
                                      (extension, bundle + ".topshelf", "SiloTVTopShelf")):
        info = plistlib.loads(archive.read(folder + "Info.plist"))
        for key, value in {
            "CFBundleIdentifier": expected, "CFBundleVersion": build,
            "CFBundleShortVersionString": version, "CFBundleSupportedPlatforms": ["AppleTVOS"],
            "CFBundleExecutable": binary, "KyroEdition": "marquee-tv", "MinimumOSVersion": "26.0",
        }.items():
            require(info.get(key) == value, f"{expected}: unexpected {key}: {info.get(key)!r}")
        require(re.fullmatch(r"(?:[A-Z0-9]+\.)?" + re.escape(bundle + ".shared"),
                             info.get("SiloKeychainAccessGroup", "")), "Wrong keychain metadata")
        with archive.open(folder + binary) as stream:
            require(stream.read(8) == bytes.fromhex("cffaedfe0c000001"), "Not thin arm64 Mach-O")
        if folder == root:
            require(info.get("CFBundleDisplayName") == "Kyro X Marquee", "Wrong display name")
            require([s for entry in info["CFBundleURLTypes"] for s in entry["CFBundleURLSchemes"]]
                    == ["kyro-marquee-tv"], "Wrong URL scheme")
        else:
            require(info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.tv-top-shelf",
                    "Wrong extension point")
    for name in ("AetherLibavcodec", "AetherLibavformat", "AetherLibavutil", "AetherLibavfilter"):
        require(f"{root}Frameworks/{name}.framework/{name}" in names, f"Missing {name}")
print("Marquee TV IPA identity and integrity verified")
