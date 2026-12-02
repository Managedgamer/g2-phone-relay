"""Write source.json: the SideStore/AltStore "source" that offers each new build.

GitHub Actions runs this after building, then publishes G2Relay.ipa and
source.json as a new GitHub release. SideStore watches
    https://github.com/<repo>/releases/latest/download/source.json
(which always points at the newest release) and shows "Update" when the
version or build number differs from the installed one.

    python3 tools/make_source.py <path/to/G2Relay.app> <G2Relay.ipa> <repo> <tag> <notes>

Format: https://faq.altstore.io/developers/make-a-source (AltStore 2 fields,
plus the older top-level fields for older SideStore versions).
"""

import json
import os
import plistlib
import sys
from datetime import datetime, timezone


def main() -> None:
    app, ipa, repo, tag, notes = sys.argv[1:6]
    with open(os.path.join(app, "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    size = os.path.getsize(ipa)
    when = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    download = f"https://github.com/{repo}/releases/download/{tag}/G2Relay.ipa"
    icon = f"https://raw.githubusercontent.com/{repo}/main/assets/icon.png"
    notes = notes.strip().splitlines()[0] if notes.strip() else f"Build {build}"
    # SideStore refuses apps whose permissions don't match what the source lists.
    # An unsigned build carries no entitlements; the privacy texts come from Info.plist.
    privacy = {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("Description")}
    app_entry = {
        "name": "G2 Relay",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": repo.split("/")[0],
        "subtitle": "Links Even G2 glasses to your PC",
        "localizedDescription": (
            "Holds the Bluetooth link to Even G2 glasses and relays the PC's apps to them."
        ),
        "iconURL": icon,
        "tintColor": "3CE678",
        "category": "utilities",
        "versions": [
            {
                "version": version,
                "buildVersion": build,
                "date": when,
                "downloadURL": download,
                "size": size,
                "localizedDescription": notes,
                "minOSVersion": info.get("MinimumOSVersion", "17.0"),
            }
        ],
        "appPermissions": {"entitlements": [], "privacy": privacy},
        # Older SideStore/AltStore versions read these instead of "versions".
        "version": version,
        "versionDate": when,
        "versionDescription": notes,
        "downloadURL": download,
        "size": size,
    }
    source = {
        "name": "G2 Relay",
        "identifier": f"{info['CFBundleIdentifier']}.source",
        "sourceURL": f"https://github.com/{repo}/releases/latest/download/source.json",
        "subtitle": "Builds of the G2 Relay iPhone app",
        "iconURL": icon,
        "tintColor": "3CE678",
        "apps": [app_entry],
        "news": [],
    }
    with open("source.json", "w") as f:
        json.dump(source, f, indent=2)
    print(f"source.json: G2 Relay {version} (build {build}), {size} bytes, {download}")


if __name__ == "__main__":
    main()
