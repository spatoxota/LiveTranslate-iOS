"""Check the P0 .app/.appex shape and create a fixed-layout IPA."""

import argparse
from pathlib import Path
import plistlib
import stat
import sys
import zipfile

APP_NAME = "LiveTranslateProbe.app"
EXTENSION_NAME = "LiveTranslateBroadcast.appex"
APP_DISPLAY_NAME = "LiveTranslate Probe"
EXTENSION_DISPLAY_NAME = "LiveTranslate Broadcast"
APP_ID = "org.spatoxota.LiveTranslateProbe"
APP_GROUP = "group.org.spatoxota.LiveTranslateProbe"
GROUP_ENTITLEMENTS = {"com.apple.security.application-groups": [APP_GROUP]}
ARCHIVE_EPOCH = (1980, 1, 1, 0, 0, 0)


def read_plist(path):
    with path.open("rb") as source:
        value = plistlib.load(source)
    if not isinstance(value, dict):
        raise ValueError(f"{path.name}: expected a plist dictionary")
    return value


def checked_executables(app):
    if app.name != APP_NAME or not app.is_dir() or app.is_symlink():
        raise ValueError(f"expected a directory named {APP_NAME}")
    plugins = app / "PlugIns"
    extension = plugins / EXTENSION_NAME
    if (
        not plugins.is_dir()
        or plugins.is_symlink()
        or not extension.is_dir()
        or extension.is_symlink()
        or list(plugins.iterdir()) != [extension]
    ):
        raise ValueError("expected exactly one embedded broadcast extension")

    app_info = read_plist(app / "Info.plist")
    extension_info = read_plist(extension / "Info.plist")
    checks = (
        (app, app_info, APP_ID, "APPL", "LiveTranslateProbe", APP_DISPLAY_NAME),
        (
            extension, extension_info, APP_ID + ".Broadcast", "XPC!",
            "LiveTranslateBroadcast", EXTENSION_DISPLAY_NAME,
        ),
    )
    executables = []
    for bundle, info, identifier, package_type, executable, display_name in checks:
        # AltStore can use the display name when registering an App ID.
        if info.get("CFBundleName") != executable or info.get("CFBundleDisplayName") != display_name:
            raise ValueError(f"{bundle.name}: unexpected signing bundle names")
        minimum = info.get("MinimumOSVersion")
        if (
            info.get("CFBundleIdentifier") != identifier
            or info.get("CFBundlePackageType") != package_type
            or info.get("CFBundleExecutable") != executable
            or minimum not in ("18.0", "18.0.0")
            or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]
            or info.get("ProbeAppGroup") != APP_GROUP
        ):
            raise ValueError(f"{bundle.name}: unexpected iPhoneOS bundle metadata")
        executable_path = bundle / executable
        if not executable_path.is_file() or executable_path.is_symlink():
            raise ValueError(f"{bundle.name}: executable missing")
        if not (executable_path.stat().st_mode & stat.S_IXUSR):
            raise ValueError(f"{bundle.name}: executable mode missing")
        if (bundle / "embedded.mobileprovision").exists():
            raise ValueError(f"{bundle.name}: provisioning profile may not enter the artifact")
        executables.append(executable_path)

    if app_info.get("UIBackgroundModes") != ["audio"]:
        raise ValueError("expected only the PiP/audio background mode")
    if any(
        key in info
        for info in (app_info, extension_info)
        for key in (
            "NSMicrophoneUsageDescription",
            "NSPhotoLibraryUsageDescription",
            "NSPhotoLibraryAddUsageDescription",
            "NSSpeechRecognitionUsageDescription",
            "NSCameraUsageDescription",
        )
    ):
        raise ValueError("unexpected sensitive-permission description in the P0 app")
    if extension_info.get("NSExtension") != {
        "NSExtensionPointIdentifier": "com.apple.broadcast-services-upload",
        "NSExtensionPrincipalClass": "LiveTranslateBroadcast.SampleHandler",
        "RPBroadcastProcessMode": "RPBroadcastProcessModeSampleBuffer",
    }:
        raise ValueError("unexpected ReplayKit extension configuration")
    return tuple(executables)


def bundle_members(app):
    executable_set = set(checked_executables(app))
    members = []
    for child in sorted(app.rglob("*")):
        relative = child.relative_to(app)
        attrs = child.lstat()
        if stat.S_ISDIR(attrs.st_mode):
            continue
        if not stat.S_ISREG(attrs.st_mode) or attrs.st_nlink != 1:
            raise ValueError(f"non-regular bundle entry: {relative.as_posix()}")
        if (
            child.name == "embedded.mobileprovision"
            or child.suffix.lower() in {".mobileprovision", ".provisionprofile", ".p12", ".pfx"}
        ):
            raise ValueError(f"unexpected provisioned or credential material: {relative.as_posix()}")
        mode = 0o755 if child in executable_set else 0o644
        if attrs.st_mode & 0o777 != mode:
            raise ValueError(f"unexpected file permissions: {relative.as_posix()}")
        archive_path = f"Payload/{APP_NAME}/{relative.as_posix()}"
        members.append((archive_path, child, mode))
    return members


def check_entitlements(*paths):
    for path in paths:
        if read_plist(path) != GROUP_ENTITLEMENTS:
            raise ValueError("ad-hoc signature must carry only the exact project App Group")


def write_ipa(app, output):
    if output.suffix.lower() != ".ipa" or output.resolve().is_relative_to(app.resolve()):
        raise ValueError("output must be an .ipa outside the app bundle")
    members = bundle_members(app)
    for bundle in (app, app / "PlugIns" / EXTENSION_NAME):
        signature_resources = bundle / "_CodeSignature" / "CodeResources"
        if not signature_resources.is_file():
            raise ValueError(f"{bundle.name}: code-signature seal is missing")

    # Fixed entry order, modes and ZIP timestamps. Build bytes (SDK/load
    # commands, generated code, signatures) need not be reproducible.
    created = False
    try:
        with output.open("xb") as raw:
            created = True
            with zipfile.ZipFile(raw, "w") as archive:
                for archive_path, child, mode in members:
                    entry = zipfile.ZipInfo(archive_path, ARCHIVE_EPOCH)
                    entry.create_system = 3
                    entry.external_attr = (stat.S_IFREG | mode) << 16
                    archive.writestr(entry, child.read_bytes(), compress_type=zipfile.ZIP_STORED)

        # Verify the written artifact against the exact signed input files.
        with zipfile.ZipFile(output) as archive:
            if archive.namelist() != [name for name, _, _ in members] or archive.testzip() is not None:
                raise ValueError("IPA archive listing or integrity check failed")
            for archive_path, child, mode in members:
                info = archive.getinfo(archive_path)
                if ((info.external_attr >> 16) & 0o777) != mode or archive.read(info) != child.read_bytes():
                    raise ValueError(f"IPA entry changed: {archive_path}")
    except BaseException:
        if created:
            output.unlink(missing_ok=True)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check-app").add_argument("app", type=Path)
    entitlements = commands.add_parser("check-entitlements")
    entitlements.add_argument("host", type=Path)
    entitlements.add_argument("extension", type=Path)
    pack = commands.add_parser("pack")
    pack.add_argument("app", type=Path)
    pack.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "check-app":
            checked_executables(args.app)
        elif args.command == "check-entitlements":
            check_entitlements(args.host, args.extension)
        else:
            write_ipa(args.app, args.output)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        print(f"IPA check failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
