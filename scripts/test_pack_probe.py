import plistlib
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

from pack_probe import (
    APP_DISPLAY_NAME,
    APP_GROUP,
    APP_ID,
    APP_NAME,
    ARCHIVE_EPOCH,
    EXTENSION_DISPLAY_NAME,
    EXTENSION_NAME,
    GROUP_ENTITLEMENTS,
    check_entitlements,
    checked_executables,
    read_plist,
    write_ipa,
)

ROOT = Path(__file__).resolve().parent.parent


class SourceContractTest(unittest.TestCase):
    def test_source_metadata(self):
        host = read_plist(ROOT / "Config/Host-Info.plist")
        broadcast = read_plist(ROOT / "Config/Broadcast-Info.plist")
        self.assertEqual(host["CFBundleDisplayName"], APP_DISPLAY_NAME)
        self.assertEqual(broadcast["CFBundleDisplayName"], EXTENSION_DISPLAY_NAME)
        for info in (host, broadcast):
            self.assertEqual(info["CFBundleName"], "$(PRODUCT_NAME)")
            name = info["CFBundleDisplayName"]
            self.assertTrue(name.strip() and name.isascii())
        self.assertEqual(host["ProbeAppGroup"], APP_GROUP)
        self.assertEqual(broadcast["ProbeAppGroup"], APP_GROUP)
        self.assertEqual(read_plist(ROOT / "Config/Probe.entitlements"), GROUP_ENTITLEMENTS)
        self.assertEqual(host["UIBackgroundModes"], ["audio"])
        self.assertEqual(
            broadcast["NSExtension"],
            {
                "NSExtensionPointIdentifier": "com.apple.broadcast-services-upload",
                "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).SampleHandler",
                "RPBroadcastProcessMode": "RPBroadcastProcessModeSampleBuffer",
            },
        )

    def test_fixed_target_ids_and_shared_scheme(self):
        project = (ROOT / "LiveTranslateProbe.xcodeproj/project.pbxproj").read_text()
        scheme = ET.parse(
            ROOT / "LiveTranslateProbe.xcodeproj/xcshareddata/xcschemes/LiveTranslateProbe.xcscheme"
        )
        targets = scheme.findall("./BuildAction/BuildActionEntries/BuildActionEntry/BuildableReference")
        self.assertEqual(len(targets), 1)
        self.assertEqual(targets[0].get("BlueprintName"), "LiveTranslateProbe")
        self.assertIn(targets[0].get("BlueprintIdentifier"), project)
        self.assertEqual(project.count("IPHONEOS_DEPLOYMENT_TARGET = 18.0;"), 2)
        self.assertIn('productType = "com.apple.product-type.app-extension";', project)
        self.assertIn("dstSubfolderSpec = 13;", project)
        for file_name, identifier in (
            ("Host", APP_ID),
            ("Broadcast", APP_ID + ".Broadcast"),
        ):
            xcconfig = (ROOT / "Config" / f"{file_name}.xcconfig").read_text()
            self.assertIn(f"PRODUCT_BUNDLE_IDENTIFIER = {identifier}\n", xcconfig)
            self.assertIn("CODE_SIGN_ENTITLEMENTS = Config/Probe.entitlements\n", xcconfig)


class PackageProbeTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.app = self.folder / APP_NAME
        self.extension = self.app / "PlugIns" / EXTENSION_NAME
        self.ipa = self.folder / "probe.ipa"
        self.extension.mkdir(parents=True)
        for bundle, executable, identifier, package, config in (
            (self.app, "LiveTranslateProbe", APP_ID, "APPL", "Host"),
            (self.extension, "LiveTranslateBroadcast", APP_ID + ".Broadcast", "XPC!", "Broadcast"),
        ):
            info = read_plist(ROOT / "Config" / f"{config}-Info.plist")
            info.update(
                CFBundleExecutable=executable,
                CFBundleName=executable,
                CFBundleIdentifier=identifier,
                CFBundlePackageType=package,
                CFBundleSupportedPlatforms=["iPhoneOS"],
                MinimumOSVersion="18.0",
            )
            if config == "Broadcast":
                info["NSExtension"]["NSExtensionPrincipalClass"] = "LiveTranslateBroadcast.SampleHandler"
            (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
            (bundle / "Info.plist").chmod(0o644)
            (bundle / executable).write_bytes(b"fixture executable")
            (bundle / executable).chmod(0o755)
            signature = bundle / "_CodeSignature"
            signature.mkdir()
            (signature / "CodeResources").write_bytes(b"fixture signature")
            (signature / "CodeResources").chmod(0o644)

    def test_archive_layout_permissions_and_repeatability(self):
        write_ipa(self.app, self.ipa)
        second = self.folder / "second.ipa"
        write_ipa(self.app, second)
        self.assertEqual(self.ipa.read_bytes(), second.read_bytes())
        with zipfile.ZipFile(self.ipa) as archive:
            infos = archive.infolist()
            self.assertTrue(all(info.date_time == ARCHIVE_EPOCH for info in infos))
            self.assertTrue(all(info.filename.startswith(f"Payload/{APP_NAME}/") for info in infos))
            self.assertEqual(len(infos), 6)
            binary = f"Payload/{APP_NAME}/PlugIns/{EXTENSION_NAME}/LiveTranslateBroadcast"
            self.assertEqual((archive.getinfo(binary).external_attr >> 16) & 0o777, 0o755)
            self.assertEqual(archive.read(binary), b"fixture executable")

    def test_wrong_platform_or_minimum_is_rejected(self):
        info_path = self.extension / "Info.plist"
        original = read_plist(info_path)
        for override in ({"CFBundleSupportedPlatforms": ["iPhoneSimulator"]}, {"MinimumOSVersion": "26.0"}):
            with self.subTest(override=override):
                info_path.write_bytes(plistlib.dumps({**original, **override}))
                with self.assertRaisesRegex(ValueError, "bundle metadata"):
                    checked_executables(self.app)

    def test_signing_names_must_be_resolved_ascii_for_both_bundles(self):
        for bundle in (self.app, self.extension):
            info_path = bundle / "Info.plist"
            original = read_plist(info_path)
            for key in ("CFBundleName", "CFBundleDisplayName"):
                for invalid in (None, "", " ", "Проверка захвата", "$(PRODUCT_NAME)"):
                    with self.subTest(bundle=bundle.name, key=key, invalid=invalid):
                        altered = original.copy()
                        if invalid is None:
                            del altered[key]
                        else:
                            altered[key] = invalid
                        info_path.write_bytes(plistlib.dumps(altered))
                        with self.assertRaisesRegex(ValueError, "signing bundle names"):
                            write_ipa(self.app, self.ipa)
                        self.assertFalse(self.ipa.exists())
            info_path.write_bytes(plistlib.dumps(original))

    def test_second_extension_is_rejected(self):
        (self.app / "PlugIns" / "Other.appex").mkdir()
        with self.assertRaisesRegex(ValueError, "exactly one"):
            write_ipa(self.app, self.ipa)
        self.assertFalse(self.ipa.exists())

    def test_missing_or_wrong_extension_principal_is_rejected(self):
        info_path = self.extension / "Info.plist"
        info = read_plist(info_path)
        info["NSExtension"]["NSExtensionPrincipalClass"] = "Other.SampleHandler"
        info_path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "ReplayKit"):
            write_ipa(self.app, self.ipa)

    def test_profile_or_symlink_is_rejected_without_leaving_artifact(self):
        profile = self.extension / "embedded.mobileprovision"
        profile.touch()
        with self.assertRaisesRegex(ValueError, "profile"):
            write_ipa(self.app, self.ipa)
        profile.unlink()
        (self.app / "bad-link").symlink_to(self.folder)
        with self.assertRaisesRegex(ValueError, "non-regular"):
            write_ipa(self.app, self.ipa)
        self.assertFalse(self.ipa.exists())

    def test_missing_signature_seal_is_rejected(self):
        (self.extension / "_CodeSignature/CodeResources").unlink()
        with self.assertRaisesRegex(ValueError, "code-signature seal"):
            write_ipa(self.app, self.ipa)
        self.assertFalse(self.ipa.exists())

    def test_existing_archive_not_overwritten(self):
        self.ipa.write_bytes(b"original")
        with self.assertRaises(FileExistsError):
            write_ipa(self.app, self.ipa)
        self.assertEqual(self.ipa.read_bytes(), b"original")

    def test_both_entitlement_dumps_must_be_exact(self):
        host = self.folder / "host.plist"
        extension = self.folder / "broadcast.plist"
        host.write_bytes(plistlib.dumps(GROUP_ENTITLEMENTS))
        extension.write_bytes(plistlib.dumps(GROUP_ENTITLEMENTS))
        check_entitlements(host, extension)
        for altered in ({}, {**GROUP_ENTITLEMENTS, "get-task-allow": True}):
            with self.subTest(altered=altered):
                extension.write_bytes(plistlib.dumps(altered))
                with self.assertRaisesRegex(ValueError, "exact project App Group"):
                    check_entitlements(host, extension)


if __name__ == "__main__":
    unittest.main()
