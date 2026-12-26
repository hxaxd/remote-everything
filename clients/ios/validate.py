"""Validate the package and run the app's tests on an installed iPhone simulator."""

import argparse
import json
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent


def simulator():
    release = json.loads((ROOT.parent / "release.json").read_text())
    minimum = tuple(map(int, release["minimumPlatforms"]["ios"].split(".")))
    devices = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"])
    candidates = []
    for runtime, group in json.loads(devices)["devices"].items():
        match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
        if not match:
            continue
        version = tuple(map(int, match.groups()))
        if version < minimum:
            continue
        for device in group:
            name = device["name"]
            if device["isAvailable"] and name.startswith("iPhone"):
                candidates.append((version, "SE" not in name, name, device["udid"]))
    if not candidates:
        raise SystemExit("Install an iPhone simulator for iOS " + release["minimumPlatforms"]["ios"] + " or newer.")
    return max(candidates)[-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--derived-data")
    parser.add_argument("--tests-only", action="store_true")
    args = parser.parse_args()

    subprocess.run(["swift", "package", "describe"], cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
    subprocess.run(["xcodegen", "generate"], cwd=ROOT, check=True)
    settings = ["-project", "RemoteEverything.xcodeproj", "-scheme", "RemoteEverything"]
    if args.derived_data:
        settings.extend(["-derivedDataPath", args.derived_data])

    def build(action, destination):
        command = ["xcodebuild", action, *settings, "-destination", destination, "CODE_SIGNING_ALLOWED=NO"]
        subprocess.run(command, cwd=ROOT, check=True)

    build("test", f"platform=iOS Simulator,id={simulator()}")
    if not args.tests_only:
        build("analyze", "generic/platform=iOS Simulator")


if __name__ == "__main__":
    main()
