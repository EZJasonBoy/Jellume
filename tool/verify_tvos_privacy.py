"""Check tvOS target resources and optionally a built Runner.app."""

import argparse
import json
import plistlib
import subprocess
from pathlib import Path

TVOS = Path(__file__).resolve().parents[1] / "tvos"
MANIFEST = "PrivacyInfo.xcprivacy"
REASONS = {
    "FileTimestamp": "C617.1",
    "SystemBootTime": "35F9.1",
    "DiskSpace": "E174.1",
    "UserDefaults": "CA92.1",
}


def verify_project():
    project = TVOS / "Runner.xcodeproj/project.pbxproj"
    data = json.loads(subprocess.check_output(
        ["plutil", "-convert", "json", "-o", "-", project]
    ))
    objects = data["objects"]
    root = objects[data["rootObject"]]
    targets = {objects[t]["name"]: objects[t] for t in root["targets"]}

    def files(name, kind):
        for key in targets[name]["buildPhases"]:
            phase = objects[key]
            if phase["isa"] == kind:
                for item in phase["files"]:
                    yield objects[item]["fileRef"]

    if targets["TopShelf"]["productReference"] not in files("Runner", "PBXCopyFilesBuildPhase"):
        raise SystemExit("Runner does not embed TopShelf")
    for name in ("Runner", "TopShelf"):
        refs = [ref for ref in files(name, "PBXResourcesBuildPhase")
                if objects[ref].get("path") == MANIFEST]
        groups = [objects[g] for g in objects[root["mainGroup"]]["children"]
                  if objects[g].get("path") == name]
        if len(refs) != 1 or len(groups) != 1 or refs[0] not in groups[0]["children"]:
            raise SystemExit(f"{name} must copy its own {MANIFEST} exactly once")
        doc = plistlib.loads((TVOS / name / MANIFEST).read_bytes())
        expected = REASONS if name == "Runner" else {}
        entries = doc["NSPrivacyAccessedAPITypes"]
        reasons = {e["NSPrivacyAccessedAPIType"]: e["NSPrivacyAccessedAPITypeReasons"]
                   for e in entries}
        if len(entries) != len(expected) or reasons != {
            "NSPrivacyAccessedAPICategory" + key: [value] for key, value in expected.items()
        }:
            raise SystemExit(f"{name} required reasons changed")
        diagnostics = [{
            "NSPrivacyCollectedDataType": "NSPrivacyCollectedDataType" + kind,
            "NSPrivacyCollectedDataTypeLinked": False,
            "NSPrivacyCollectedDataTypeTracking": False,
            "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"],
        } for kind in ("CrashData", "OtherDiagnosticData", "CoarseLocation")] if name == "Runner" else []
        if (doc["NSPrivacyTracking"] is not False or doc["NSPrivacyTrackingDomains"] != []
                or doc["NSPrivacyCollectedDataTypes"] != diagnostics):
            raise SystemExit(f"{name} privacy declarations changed")


def verify_bundle(app):
    for name, folder in (("Runner", app), ("TopShelf", app / "PlugIns/TopShelf.appex")):
        source = TVOS / name / MANIFEST
        packaged = folder / MANIFEST
        if not packaged.is_file() or plistlib.loads(packaged.read_bytes()) != plistlib.loads(source.read_bytes()):
            raise SystemExit(f"Missing or stale {packaged}")
    for folder in (
        "PLCrashReporter.bundle",
        "Frameworks/Flutter.framework",
        "Frameworks/video_player_tvos.framework/video_player_tvos_privacy.bundle",
        "flutter_secure_storage_tvos_flutter_secure_storage_tvos.bundle",
        "shared_preferences_tvos_shared_preferences_tvos.bundle",
    ):
        path = app / folder / MANIFEST
        if not path.is_file() or not isinstance(plistlib.loads(path.read_bytes()), dict):
            raise SystemExit(f"Missing or invalid {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path)
    args = parser.parse_args()
    verify_project()
    print("tvOS privacy resources OK")
    if args.app:
        verify_bundle(args.app)
        print("tvOS packaged privacy manifests OK")
