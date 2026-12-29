#!/usr/bin/env python3
import argparse
import base64
import hashlib
from contextlib import contextmanager
import os
from pathlib import Path
import plistlib
import re
import subprocess
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit
import xml.etree.ElementTree as XML

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
PRODUCTION = "local.optiontalk.mac"
SITE = "https://psycoder.dev/blaaa/"
DEVELOPER_ID = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
REQUIRED = {
    "SUVerifyUpdateBeforeExtraction": True,
    "SURequireSignedFeed": True,
    "SURequireFeedBundleIdentifier": True,
    "SUSignedFeedFailureExpirationInterval": 0,
    "SUAllowsKeyRotationBeforeExtraction": False,
    "SUAllowsAutomaticUpdates": False,
    "SUEnableSystemProfiling": False,
}
XML.register_namespace("sparkle", SPARKLE)


def sparkle(name):
    return f"{{{SPARKLE}}}{name}"


def run(*command):
    return subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE).stdout.strip()


def require(condition, message):
    if not condition:
        raise ValueError(message)


@contextmanager
def mounted(image, root):
    mount = root / "mounted"
    mount.mkdir()
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, image)
    try:
        yield mount
    finally:
        run("hdiutil", "detach", mount)


def release_metadata(image, root, production):
    if production:
        run("codesign", "--verify", "--strict", "--test-requirement", f"={DEVELOPER_ID}", image)
        run("xcrun", "stapler", "validate", image)
    run("hdiutil", "verify", image)
    with mounted(image, root) as mount:
        app = mount / "Blaaa.app"
        require(app.is_dir() and not app.is_symlink(), "Expected Blaaa.app at the root of the DMG.")
        run("codesign", "--verify", "--deep", "--strict", app)
        if production:
            run("codesign", "--verify", "--test-requirement", f"={DEVELOPER_ID}", app)
            details = subprocess.run(["codesign", "--display", "--verbose=4", app],
                                     check=True, text=True, capture_output=True).stderr
            require("(runtime)" in details and "\nTimestamp=" in details,
                    "Release app needs hardened runtime and a secure timestamp.")
        executable = app / "Contents/MacOS/OptionTalk"
        require(run("xcrun", "lipo", "-archs", executable) == "arm64", "Expected an arm64 release executable.")
        return plistlib.loads((app / "Contents/Info.plist").read_bytes())


def previous_build(previous, bundle, signer, root):
    require(previous != "first", "Supply the current signed appcast file instead of --previous first.")
    # Verify and parse the same snapshot even if the input path is replaced.
    snapshot = root / "previous-appcast.xml"
    snapshot.write_bytes(Path(previous).read_bytes())
    try:
        run(*signer, "--verify", snapshot)
    except subprocess.CalledProcessError as error:
        raise ValueError("Previous appcast signature could not be verified with the selected Sparkle key.") from error
    rss = XML.parse(snapshot).getroot()
    channels = rss.findall("channel")
    require(rss.tag == "rss" and rss.get("version") == "2.0" and len(channels) == 1,
            "Previous appcast must be an RSS 2.0 feed with one channel.")
    channel = channels[0]
    identifiers = channel.findall(sparkle("bundleIdentifier"))
    require(len(identifiers) == 1 and len(identifiers[0]) == 0 and identifiers[0].text == bundle,
            "Previous appcast has a missing, ambiguous or different bundle identifier.")
    items = set(channel.findall("item"))
    require(all(element in items for element in rss.iter() if element.tag.rsplit("}", 1)[-1] == "item"),
            "Previous appcast has a misplaced release item.")
    if not items:
        require(all(channel.findtext(tag, "").strip() for tag in ("title", "link", "description")),
                "Previous empty appcast is missing RSS channel metadata.")
        return None

    builds = []
    for item in items:
        versions = item.findall(sparkle("version"))
        require(len(versions) == 1 and len(versions[0]) == 0 and re.fullmatch(r"[1-9][0-9]*", versions[0].text or ""),
                "Previous appcast has no valid build sequence.")
        builds.append(int(versions[0].text))
    return max(builds)


def publish_local(args):
    image = args.image.resolve(strict=True)
    tools = args.sparkle_bin.resolve(strict=True)
    test = args.test_key_file is not None
    if test:
        require(not args.account and args.test_public_key, "Supply the isolated test key pair.")
        signer = [tools / "sign_update", "--ed-key-file", args.test_key_file.resolve(strict=True)]
        public_key = args.test_public_key
    else:
        require(args.account and not args.test_public_key, "Supply the provisioned Blaaa Sparkle Keychain account.")
        signer = [tools / "sign_update", "--account", args.account]
        public_key = run(tools / "generate_keys", "--account", args.account, "-p")

    require(args.output.name == "appcast.xml", "Output must be named appcast.xml.")
    require(not args.output.exists(), "Choose an output path without an existing appcast.")
    notes = args.notes.read_text(encoding="utf-8").strip()
    require(notes, "Release notes are required.")
    with TemporaryDirectory(prefix=".blaaa-appcast-", dir=args.output.parent) as temp:
        root = Path(temp)
        info = release_metadata(image, root, production=not test)
        bundle = info["CFBundleIdentifier"]
        feed = info["SUFeedURL"]
        if test:
            url = urlsplit(feed)
            require(bundle.startswith("local.optiontalk.updatertest.") and url.scheme == "http"
                    and url.hostname == "127.0.0.1" and url.port and url.path == "/appcast.xml"
                    and not (url.username or url.password or url.query or url.fragment),
                    "Test signing requires an isolated bundle and a loopback appcast.")
            site = f"http://127.0.0.1:{url.port}/"
        else:
            require(bundle == PRODUCTION and feed == SITE + "appcast.xml", "Unexpected release channel.")
            site = SITE
        key_bytes = base64.b64decode(public_key, validate=True)
        require(len(key_bytes) == 32 and public_key == info["SUPublicEDKey"], "DMG has a different Sparkle public key.")
        require(all(info.get(key) == value for key, value in REQUIRED.items()), "DMG has unsafe updater settings.")
        version = info["CFBundleShortVersionString"]
        build = info["CFBundleVersion"]
        minimum = info["LSMinimumSystemVersion"]
        require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) and re.fullmatch(r"[1-9][0-9]*", build)
                and re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", minimum), "Invalid release version or minimum macOS.")
        require(image.name == f"Blaaa-{version}-{build}-macos-arm64.dmg", "DMG name does not match its signed app.")
        prior = previous_build(args.previous, bundle, signer, root)
        if prior is None:
            if build != "15":
                require(build == "16" and args.predecessor_image and args.predecessor_sha256 and args.predecessor_signature,
                        "Only build 15 may follow the signed empty appcast without a verified shipped predecessor for build 16.")
                predecessor = args.predecessor_image.resolve(strict=True)
                require(hashlib.sha256(predecessor.read_bytes()).hexdigest() == args.predecessor_sha256,
                        "Shipped predecessor checksum does not match the release record.")
                run(*signer, "--verify", predecessor, args.predecessor_signature)
                old_root = root / "predecessor"
                old_root.mkdir()
                old = release_metadata(predecessor, old_root, production=not test)
                require(old["CFBundleIdentifier"] == bundle and old["SUPublicEDKey"] == public_key
                        and old["SUFeedURL"] == feed and old["CFBundleVersion"] == "15"
                        and old["CFBundleShortVersionString"] == "1.0.2" and version == "1.0.3",
                        "Expected the signed shipped 1.0.2 build 15 predecessor on the same channel and key.")
        else:
            require(int(build) > prior, "Build must advance past the previous signed appcast.")

        signature = run(*signer, "-p", image)
        run(*signer, "--verify", image, signature)
        rss = XML.Element("rss", version="2.0")
        channel = XML.SubElement(rss, "channel")
        XML.SubElement(channel, "title").text = "Blaaa"
        XML.SubElement(channel, "link").text = site
        XML.SubElement(channel, "description").text = "Blaaa for macOS"
        XML.SubElement(channel, sparkle("bundleIdentifier")).text = bundle
        item = XML.SubElement(channel, "item")
        XML.SubElement(item, "title").text = f"Blaaa {version}"
        XML.SubElement(item, sparkle("version")).text = build
        XML.SubElement(item, sparkle("shortVersionString")).text = version
        XML.SubElement(item, sparkle("minimumSystemVersion")).text = minimum
        XML.SubElement(item, sparkle("hardwareRequirements")).text = "arm64"
        XML.SubElement(item, "description", {sparkle("format"): "markdown"}).text = notes
        XML.SubElement(item, "enclosure", {
            "url": site + (f"downloads/{version}-{build}/" if not test else "") + image.name,
            "type": "application/octet-stream",
            "length": str(image.stat().st_size),
            sparkle("edSignature"): signature,
        })
        # Preserve the already verified history snapshot, not a newly read input path.
        for previous_item in XML.parse(root / "previous-appcast.xml").findall("./channel/item"):
            channel.append(previous_item)
        XML.indent(rss)
        appcast = root / "appcast.xml"
        XML.ElementTree(rss).write(appcast, encoding="utf-8", xml_declaration=True)
        run(*signer, appcast)
        run(*signer, "--verify", appcast)
        os.link(appcast, args.output)
        print(f"Verified signed appcast for Blaaa {version} ({build}): {args.output}")


def main():
    parser = argparse.ArgumentParser(description="Sign a local appcast for the exact finalized Blaaa DMG.")
    parser.add_argument("--sparkle-bin", type=Path, required=True)
    parser.add_argument("--account")
    parser.add_argument("--test-key-file", type=Path)
    parser.add_argument("--test-public-key")
    parser.add_argument("--previous", required=True,
                        help="Path to the current signed appcast. A signed empty feed can bootstrap build 15.")
    parser.add_argument("--predecessor-image", type=Path, help="Shipped build 15 DMG when bootstrapping build 16 from the empty feed.")
    parser.add_argument("--predecessor-sha256", help="SHA-256 from the shipped predecessor release record.")
    parser.add_argument("--predecessor-signature", help="Existing Sparkle enclosure signature from the predecessor release record.")
    parser.add_argument("--notes", type=Path, required=True, help="Markdown release notes embedded in the signed feed.")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("image", type=Path)
    try:
        publish_local(parser.parse_args())
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError, XML.ParseError) as error:
        parser.exit(1, f"Appcast generation failed: {error}\n")


if __name__ == "__main__":
    main()
