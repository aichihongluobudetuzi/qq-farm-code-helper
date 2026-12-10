#!/usr/bin/env python3
"""Package a separate ad-hoc signed IPA for TrollStore / jailbroken TrollStore Lite.

Usage: package-trollstore.py <FarmHelper.app> <output.ipa>
Requires macOS codesign. Does not modify the source archive or use Apple credentials.
"""
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

TEAM = "TROLLTROLL"  # Local ad-hoc identifier, not an Apple developer team.
APP_ID = "io.github.ccpopy.farmhelper"
GROUP = "group." + APP_ID
KEYCHAIN = TEAM + "." + APP_ID
ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.run(args, check=True, capture_output=True)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def write_plist(path, value):
    path.write_bytes(plistlib.dumps(value))


def expand(value):
    if isinstance(value, str):
        return value.replace("$(AppIdentifierPrefix)", TEAM + ".")
    if isinstance(value, list):
        return [expand(item) for item in value]
    if isinstance(value, dict):
        return {key: expand(item) for key, item in value.items()}
    return value


def check_entitlements(ent, identifier):
    expected = {
        "application-identifier": TEAM + "." + identifier,
        "com.apple.developer.team-identifier": TEAM,
        "com.apple.developer.networking.networkextension": ["packet-tunnel-provider"],
        "com.apple.security.application-groups": [GROUP],
        "keychain-access-groups": [KEYCHAIN],
    }
    for key, value in expected.items():
        if ent.get(key) != value:
            raise ValueError(f"{identifier}: incorrect {key}: {ent.get(key)!r}")
    if "$(" in str(ent):
        raise ValueError(f"{identifier}: unresolved entitlement variable")


def sign_bundle(bundle, identifier, template, stage):
    info_path = bundle / "Info.plist"
    info = read_plist(info_path)
    if info["CFBundleIdentifier"] != identifier:
        raise ValueError(f"Unexpected bundle identifier in {bundle}")
    if (bundle / "embedded.mobileprovision").exists():
        raise ValueError("Expected an unsigned archive without provisioning profiles")
    info["SharedKeychainAccessGroup"] = KEYCHAIN
    info["FarmHelperTrollStoreBuild"] = True
    write_plist(info_path, info)
    ent = expand(read_plist(ROOT / "Config" / template))
    ent["application-identifier"] = TEAM + "." + identifier
    ent["com.apple.developer.team-identifier"] = TEAM
    check_entitlements(ent, identifier)
    ent_path = stage / (bundle.name + ".entitlements.plist")
    write_plist(ent_path, ent)
    run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none",
        "--generate-entitlement-der", "--entitlements", str(ent_path), str(bundle))
    # Inspect what codesign embedded, not just the input entitlement files.
    signed = plistlib.loads(run("/usr/bin/codesign", "-d", "--entitlements", ":-",
                               str(bundle)).stdout)
    check_entitlements(signed, identifier)
    if read_plist(info_path)["SharedKeychainAccessGroup"] not in signed["keychain-access-groups"]:
        raise ValueError(f"{identifier}: Info.plist and signed Keychain groups differ")
    print(f"Verified signed entitlements: {identifier}")


def main():
    if len(sys.argv) != 3:
        raise ValueError("Usage: package-trollstore.py <FarmHelper.app> <output.ipa>")
    source = Path(sys.argv[1]).resolve(strict=True)
    output = Path(sys.argv[2]).resolve()
    if not source.is_dir() or source.suffix != ".app" or output.suffix != ".ipa":
        raise ValueError("Expected an .app directory and .ipa output")
    if source == output or source in output.parents:
        raise ValueError("Output must be outside the source app")
    with tempfile.TemporaryDirectory(prefix="farmhelper-trollstore-") as tmp:
        stage = Path(tmp).resolve()
        app = stage / source.name
        shutil.copytree(source, app, symlinks=True)
        extension = app / "PlugIns" / "FarmHelperTunnel.appex"
        if not extension.is_dir():
            raise ValueError("FarmHelperTunnel.appex is missing")
        # Sign embedded libraries first, then the extension, and finally the host.
        nested = [p for p in app.rglob("*")
                  if (p.suffix == ".framework" and p.is_dir())
                  or (p.suffix == ".dylib" and p.is_file())]
        for path in sorted(nested, key=lambda p: len(p.parts), reverse=True):
            run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(path))
        sign_bundle(extension, APP_ID + ".tunnel", "FarmHelperTunnel.entitlements", stage)
        sign_bundle(app, APP_ID, "FarmHelper.entitlements", stage)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
        subprocess.run(["bash", str(ROOT / "scripts" / "package-ipa.sh"), str(app), str(output)],
                       check=True)
    print(f"TrollStore package: {output}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"TrollStore packaging failed: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.decode(errors="replace"), file=sys.stderr)
        sys.exit(1)
