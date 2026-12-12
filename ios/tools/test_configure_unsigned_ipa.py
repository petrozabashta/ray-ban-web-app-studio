import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path

from configure_unsigned_ipa import configure_ipa


class ConfigureUnsignedIPATests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.directory = Path(self.temporary_directory.name)
        self.input_ipa = self.directory / "input.ipa"
        self.output_ipa = self.directory / "configured.ipa"
        info = {
            "CFBundleIdentifier": "com.example.FrameLoop",
            "CFBundleExecutable": "FrameLoop",
            "CFBundleURLTypes": [
                {
                    "CFBundleURLName": "com.example.FrameLoop",
                    "CFBundleURLSchemes": ["glassesframeloop"],
                }
            ],
            "MWDAT": {
                "AppLinkURLScheme": "glassesframeloop://",
                "TeamID": "",
            },
        }
        with zipfile.ZipFile(self.input_ipa, "w") as archive:
            archive.writestr(
                "Payload/GlassesZoom.app/Info.plist",
                plistlib.dumps(info, fmt=plistlib.FMT_BINARY),
            )
            archive.writestr("Payload/GlassesZoom.app/FrameLoop", b"executable")

    def tearDown(self) -> None:
        self.temporary_directory.cleanup()

    def test_sets_team_bundle_id_and_preserves_url_scheme(self) -> None:
        bundle_id = configure_ipa(self.input_ipa, self.output_ipa, "a1b2c3d4e5")

        self.assertEqual(bundle_id, "com.petrozabashta.glasseszoom")
        with zipfile.ZipFile(self.output_ipa) as archive:
            info = plistlib.loads(
                archive.read("Payload/GlassesZoom.app/Info.plist")
            )

        self.assertEqual(info["CFBundleIdentifier"], bundle_id)
        self.assertEqual(info["MWDAT"]["TeamID"], "A1B2C3D4E5")
        self.assertEqual(
            info["CFBundleURLTypes"][0]["CFBundleURLSchemes"],
            ["glassesframeloop"],
        )
        self.assertEqual(
            info["CFBundleURLTypes"][0]["CFBundleURLName"],
            bundle_id,
        )

    def test_rejects_archive_with_embedded_profile(self) -> None:
        with zipfile.ZipFile(self.input_ipa, "a") as archive:
            archive.writestr(
                "Payload/GlassesZoom.app/embedded.mobileprovision",
                b"profile",
            )

        with self.assertRaisesRegex(ValueError, "must not contain"):
            configure_ipa(self.input_ipa, self.output_ipa, "A1B2C3D4E5")

    def test_leaves_team_id_unchanged_when_not_provided(self) -> None:
        configure_ipa(self.input_ipa, self.output_ipa)

        with zipfile.ZipFile(self.output_ipa) as archive:
            info = plistlib.loads(
                archive.read("Payload/GlassesZoom.app/Info.plist")
            )

        self.assertEqual(info["MWDAT"]["TeamID"], "")


if __name__ == "__main__":
    unittest.main()
