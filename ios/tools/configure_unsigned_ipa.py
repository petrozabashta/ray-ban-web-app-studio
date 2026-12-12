import argparse
import hashlib
import os
import plistlib
import re
import tempfile
import zipfile
from pathlib import Path


APP_NAME = "GlassesZoom.app"
URL_SCHEME = "glassesframeloop"
TEAM_ID_PATTERN = re.compile(r"^[A-Z0-9]{10}$")
BUNDLE_ID_PATTERN = re.compile(r"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")


def configured_bundle_id() -> str:
    config_path = Path(__file__).parents[1] / "FrameLoop" / "App.xcconfig"
    config = config_path.read_text(encoding="utf-8")
    values = re.findall(
        r"^\s*GLASSES_ZOOM_BUNDLE_ID\s*=\s*([A-Za-z0-9.-]+)\s*$",
        config,
        flags=re.MULTILINE,
    )
    if len(values) != 1 or not BUNDLE_ID_PATTERN.fullmatch(values[0]):
        raise ValueError(f"Expected one valid GLASSES_ZOOM_BUNDLE_ID in {config_path}.")
    return values[0]


def configure_ipa(input_path: Path, output_path: Path, team_id: str = "") -> str:
    if input_path.resolve() == output_path.resolve():
        raise ValueError("Input and output IPA paths must be different.")
    if output_path.exists():
        raise FileExistsError(f"Output already exists: {output_path}")

    team_id = team_id.strip().upper()
    if team_id and not TEAM_ID_PATTERN.fullmatch(team_id):
        raise ValueError("Apple Team ID must contain exactly 10 letters or digits.")

    bundle_id = configured_bundle_id()
    with zipfile.ZipFile(input_path, "r") as source:
        entries = source.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)):
            raise ValueError("IPA contains duplicate ZIP entries.")

        app_roots = {
            "/".join(name.split("/")[:2])
            for name in names
            if name.startswith("Payload/") and name.split("/")[1].endswith(".app")
        }
        expected_app_root = f"Payload/{APP_NAME}"
        if app_roots != {expected_app_root}:
            raise ValueError(f"IPA must contain only {expected_app_root}.")
        if any(
            name.rsplit("/", 1)[-1] == "embedded.mobileprovision"
            for name in names
        ):
            raise ValueError("Unsigned IPA must not contain embedded.mobileprovision.")

        info_path = f"{expected_app_root}/Info.plist"
        if names.count(info_path) != 1:
            raise ValueError(f"IPA must contain exactly one {info_path}.")
        info_data = source.read(info_path)
        info = plistlib.loads(info_data)
        if not isinstance(info, dict):
            raise ValueError("App Info.plist must contain a dictionary.")

        wearables = info.get("MWDAT")
        if not isinstance(wearables, dict):
            raise ValueError("App Info.plist is missing the MWDAT dictionary.")
        if wearables.get("AppLinkURLScheme") != f"{URL_SCHEME}://":
            raise ValueError(f"MWDAT.AppLinkURLScheme must be {URL_SCHEME}://.")

        url_types = info.get("CFBundleURLTypes")
        if not isinstance(url_types, list):
            raise ValueError("App Info.plist is missing CFBundleURLTypes.")
        matching_url_types = [
            item
            for item in url_types
            if isinstance(item, dict)
            and isinstance(item.get("CFBundleURLSchemes"), list)
            and URL_SCHEME in item["CFBundleURLSchemes"]
        ]
        if not matching_url_types:
            raise ValueError(f"CFBundleURLTypes does not register {URL_SCHEME}.")

        executable = info.get("CFBundleExecutable")
        if not isinstance(executable, str) or f"{expected_app_root}/{executable}" not in names:
            raise ValueError("App executable is missing from the IPA.")

        info["CFBundleIdentifier"] = bundle_id
        for item in matching_url_types:
            item["CFBundleURLName"] = bundle_id
        if team_id:
            wearables["TeamID"] = team_id
        info["MWDAT"] = wearables

        plist_format = (
            plistlib.FMT_BINARY if info_data.startswith(b"bplist00") else plistlib.FMT_XML
        )
        updated_info = plistlib.dumps(info, fmt=plist_format, sort_keys=False)

        output_path.parent.mkdir(parents=True, exist_ok=True)
        file_descriptor, temporary_name = tempfile.mkstemp(
            prefix=f".{output_path.name}.",
            suffix=".tmp",
            dir=output_path.parent,
        )
        os.close(file_descriptor)
        try:
            with zipfile.ZipFile(temporary_name, "w") as destination:
                for entry in entries:
                    data = updated_info if entry.filename == info_path else source.read(entry)
                    destination.writestr(entry, data)
            os.replace(temporary_name, output_path)
        finally:
            if os.path.exists(temporary_name):
                os.unlink(temporary_name)

    digest = hashlib.sha256()
    with output_path.open("rb") as output_file:
        for chunk in iter(lambda: output_file.read(1024 * 1024), b""):
            digest.update(chunk)
    print(f"Configured local IPA for bundle ID {bundle_id}; Team ID was not printed.")
    print(f"Output: {output_path}")
    print(f"SHA-256: {digest.hexdigest()}")
    return bundle_id


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Set the local DAT Team ID and bundle metadata in an unsigned IPA."
    )
    parser.add_argument("input_ipa", type=Path)
    parser.add_argument(
        "output_ipa",
        type=Path,
        help="Create a separate configured IPA; the source archive is not modified.",
    )
    args = parser.parse_args()

    team_id = input(
        "Apple Team ID for the Meta integration (press Enter to leave unchanged): "
    )
    configure_ipa(args.input_ipa, args.output_ipa, team_id)


if __name__ == "__main__":
    main()
