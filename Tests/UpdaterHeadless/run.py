#!/usr/bin/env python3
from contextlib import contextmanager
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import hashlib
from pathlib import Path
import plistlib
import shutil
import signal
import socket
from socketserver import BaseRequestHandler, ThreadingTCPServer
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from uuid import uuid4
import xml.etree.ElementTree as XML


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=90, **kwargs)


@contextmanager
def read_only_image(root, host):
    image = root / "read-only.dmg"
    mount = root / "media"
    mount.mkdir()
    run("hdiutil", "create", "-quiet", "-fs", "APFS", "-format", "UDZO",
        "-srcfolder", host.parent, "-volname", "Blaaa Headless Test", image)
    try:
        run("hdiutil", "attach", "-quiet", "-readonly", "-noautoopen", "-nobrowse", "-mountpoint", mount, image)
        assert os.statvfs(mount).f_flag & os.ST_RDONLY
        yield mount / host.name
    finally:
        if os.path.ismount(mount):
            run("hdiutil", "detach", "-quiet", mount)


class UnavailableTransport(BaseRequestHandler):
    def handle(self):
        self.server.connections += 1
        self.request.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))


class FixtureFeed(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/appcast.xml":
            self.server.feed_requests += 1
            appcast = self.server.responses.pop(0) if self.server.responses else self.server.appcast
            if appcast is None:
                self.send_error(404)
            else:
                self.send_response(200)
                self.send_header("Content-Type", "application/rss+xml")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(appcast)))
                self.end_headers()
                self.wfile.write(appcast)
        else:
            self.server.other_requests.append(self.path)
            self.send_error(404)

    def log_message(self, format, *args):
        pass


def make_host(root, name, bundle_id, port, key, executable, *,
              app_name="Fixture.app", executable_name="probe", **metadata):
    host = root / name / app_name
    macos = host / "Contents/MacOS"
    macos.mkdir(parents=True)
    shutil.copy2(executable, macos / executable_name)
    info = plistlib.loads((REPO / "Resources/Info.plist").read_bytes())
    info.update(CFBundleIdentifier=bundle_id, CFBundleName="Blaaa Headless Fixture",
                CFBundleExecutable=executable_name, SUFeedURL=f"http://127.0.0.1:{port}/appcast.xml",
                SUPublicEDKey=key, SUEnableAutomaticChecks=False,
                NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
    info.update(metadata)
    (macos.parent / "Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--sign", "-", "--timestamp=none", host)
    return host


def signed_feed(root, sparkle, identifier, port, secret):
    payload = root / "unrequested-enclosure.zip"
    payload.write_bytes(b"This fixture declines the update before downloading any enclosure.")
    signer = sparkle / "bin/sign_update"
    signature = run(signer, "--ed-key-file", secret, "-p", payload, capture_output=True, text=True).stdout.strip()
    appcast = root / "appcast.xml"
    appcast.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Blaaa test</title><sparkle:bundleIdentifier>{identifier}</sparkle:bundleIdentifier>
<item><title>Headless update fixture</title><sparkle:version>9999</sparkle:version>
<enclosure url="http://127.0.0.1:{port}/{payload.name}" type="application/octet-stream"
length="{payload.stat().st_size}" sparkle:edSignature="{signature}"/></item></channel></rss>""", encoding="utf-8")
    run(signer, "--ed-key-file", secret, appcast, stdout=subprocess.DEVNULL)
    run(signer, "--ed-key-file", secret, "--verify", appcast, stdout=subprocess.DEVNULL)
    return appcast.read_bytes()


def appcast_checks(root, sparkle, identifier, port, key, secret, alternate_key, alternate_secret, probe):
    root = root / "appcast-checks"
    root.mkdir()
    namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    site = f"http://127.0.0.1:{port}/"
    signer = (sparkle / "bin/sign_update", "--ed-key-file", secret)
    notes = root / "notes.md"
    notes.write_text("Synthetic release notes.\n", encoding="utf-8")

    def history(name, *, bundle=identifier, items="", signing_key=secret):
        feed = root / f"{name}.xml"
        identity = f"<sparkle:bundleIdentifier>{bundle}</sparkle:bundleIdentifier>" if bundle else ""
        feed.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="{namespace}"><channel>
<title>Headless fixture</title><link>{site}</link><description>Fixture releases</description>
{identity}{items}</channel></rss>""", encoding="utf-8")
        if signing_key:
            run(signer[0], "--ed-key-file", signing_key, feed, stdout=subprocess.DEVNULL)
        return feed

    def image(build, version):
        host = make_host(root, f"input-{build}", identifier, port, key, probe,
                         app_name="Blaaa.app", executable_name="OptionTalk",
                         CFBundleVersion=str(build), CFBundleShortVersionString=version)
        artifact = root / f"Blaaa-{version}-{build}-macos-arm64.dmg"
        run("hdiutil", "create", "-quiet", "-fs", "APFS", "-format", "UDZO",
            "-srcfolder", host.parent, "-volname", "Blaaa Release Tool Fixture", artifact)
        return artifact

    def generate(previous, artifact, output, *, signing_key=secret, public_key=key, error=None, extra=()):
        output.parent.mkdir(exist_ok=True)
        before = output.read_bytes() if output.exists() else None
        result = subprocess.run(
            [sys.executable, REPO / "scripts/sparkle-appcast.py",
             "--sparkle-bin", sparkle / "bin", "--test-key-file", signing_key,
             "--test-public-key", public_key, "--previous", previous,
             "--notes", notes, "--output", output, *extra, artifact],
            timeout=90, capture_output=True, text=True,
        )
        detail = result.stdout + result.stderr
        if error is None:
            assert result.returncode == 0 and output.is_file(), detail
        else:
            assert result.returncode == 1 and error in detail, detail
            assert (output.read_bytes() if output.exists() else None) == before
        assert not list(output.parent.glob(".blaaa-appcast-*")), detail

    empty = history("empty")
    signed_empty = empty.read_bytes()
    altered = root / "altered.xml"
    altered.write_bytes(signed_empty.replace(b"Headless fixture", b"headless fixture"))
    wrong_bundle = history("wrong-bundle", bundle=identifier + ".different")
    wrong_key = history("wrong-key", signing_key=alternate_secret)
    unsigned = history("unsigned", signing_key=None)
    missing_bundle = history("missing-bundle", bundle=None)
    missing_version = history("missing-version", items="<item/>")
    misplaced_item = history("misplaced-item", items="<archive><item/></archive>")
    multiple_builds = history("multiple-builds", items="<item><sparkle:version>16</sparkle:version></item>"
                              "<item><sparkle:version>14</sparkle:version></item>")

    first_image = image(15, "1.0.2")
    next_image = image(16, "1.0.3")
    first = root / "first" / "appcast.xml"
    following = root / "following" / "appcast.xml"
    rejected = root / "rejected" / "appcast.xml"
    generate(empty, first_image, first)
    generate(first, next_image, following)
    predecessor_signature = run(*signer, "-p", first_image, capture_output=True, text=True).stdout.strip()
    predecessor_args = ("--predecessor-image", first_image, "--predecessor-sha256",
                        hashlib.sha256(first_image.read_bytes()).hexdigest(),
                        "--predecessor-signature", predecessor_signature)
    bootstrap = root / "bootstrap16" / "appcast.xml"
    generate(empty, next_image, bootstrap, extra=predecessor_args)
    generate(empty, next_image, rejected, extra=(*predecessor_args[:3], "0" * 64, *predecessor_args[4:]),
             error="predecessor checksum")
    generate(empty, next_image, rejected, extra=(*predecessor_args[:-1], "invalid"),
             error="Appcast generation failed")
    print("PASS: empty feed -> build 16 requires exact signed shipped build 15 predecessor; bad checksum/signature rejected", flush=True)
    assert empty.read_bytes() == signed_empty
    releases = ((first, first_image, "15", "1.0.2"), (following, next_image, "16", "1.0.3"))
    for output, artifact, build, version in releases:
        run(*signer, "--verify", output)
        items = XML.parse(output).findall("./channel/item")
        item = items[0]
        assert [entry.findtext(f"{{{namespace}}}version") for entry in items] == (["15"] if build == "15" else ["16", "15"])
        if build == "16":
            prior_item = XML.parse(first).find("./channel/item")
            assert items[1].find("enclosure").attrib == prior_item.find("enclosure").attrib
        assert item.findtext(f"{{{namespace}}}version") == build
        assert item.findtext(f"{{{namespace}}}shortVersionString") == version
        assert item.findtext(f"{{{namespace}}}minimumSystemVersion") == "27.0"
        enclosure = item.find("enclosure")
        assert enclosure.attrib["url"] == site + artifact.name
        assert int(enclosure.attrib["length"]) == artifact.stat().st_size
        run(*signer, "--verify", artifact, enclosure.attrib[f"{{{namespace}}}edSignature"])
    print("PASS: signed empty history -> build 15 -> build 16; feed and exact DMG bytes verified", flush=True)

    for previous, artifact, error in (
        ("first", first_image, "instead of --previous first"),
        (empty, next_image, "Only build 15"),
        (wrong_bundle, first_image, "bundle identifier"),
        (missing_bundle, first_image, "bundle identifier"),
        (wrong_key, first_image, "Previous appcast signature could not be verified"),
        (altered, first_image, "Previous appcast signature could not be verified"),
        (unsigned, first_image, "Previous appcast signature could not be verified"),
        (missing_version, first_image, "no valid build sequence"),
        (misplaced_item, first_image, "misplaced release item"),
        (first, first_image, "must advance"),
        (following, first_image, "must advance"),
        (multiple_builds, first_image, "must advance"),
    ):
        generate(previous, artifact, rejected, error=error)
        print(f"PASS: generator rejected {Path(previous).name} with {artifact.name} ({error})", flush=True)
    generate(empty, first_image, rejected, signing_key=alternate_secret, public_key=alternate_key,
             error="DMG has a different Sparkle public key")
    generate(empty, first_image, first, error="without an existing appcast")
    enclosure = XML.parse(first).find("./channel/item/enclosure")
    modified = root / "modified.dmg"
    modified.write_bytes(first_image.read_bytes() + b"changed")
    result = subprocess.run([*signer, "--verify", modified, enclosure.attrib[f"{{{namespace}}}edSignature"]],
                            timeout=90, text=True, capture_output=True)
    assert result.returncode != 0 and "failed to pass signing verification" in result.stdout
    print("PASS: wrong DMG key, existing output and changed enclosure bytes rejected", flush=True)
    return signed_empty, altered.read_bytes(), wrong_bundle.read_bytes(), first.read_bytes()


def clean_preferences(identifiers):
    library = Path.home() / "Library"
    for identifier in identifiers:
        subprocess.run(["defaults", "delete", identifier], capture_output=True, timeout=10)
        preferences = library / "Preferences" / (identifier + ".plist")
        preferences.unlink(missing_ok=True)
        for directory in ("Caches", "HTTPStorages"):
            path = library / directory / identifier
            if path.exists():
                shutil.rmtree(path)
            assert not path.exists()
        assert not preferences.exists()


def checks(root, sparkle, identifiers):
    swift = partial(run, "swiftc", "-module-cache-path", root / "modules")
    deferral = root / "deferral"
    swift(REPO / "Sources/OptionTalk/UpdateDeferral.swift", HERE / "DeferralChecks.swift", "-o", deferral)
    run(deferral)
    framework = sparkle / "Sparkle.xcframework/macos-arm64_x86_64"
    probe = root / "probe"
    run("xcrun", "clang", "-fobjc-arc", "-F", framework,
        "-framework", "Foundation", "-framework", "Sparkle", f"-Wl,-rpath,{framework}",
        HERE / "SparkleChecks.m", "-o", probe)
    keygen = root / "keygen.swift"
    keygen.write_text("""
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
""", encoding="utf-8")
    swift(keygen, "-o", root / "keygen")
    secret = root / "fixture-key"
    key = run(root / "keygen", secret, capture_output=True, text=True).stdout.strip()
    alternate_secret = root / "alternate-key"
    alternate_key = run(root / "keygen", alternate_secret, capture_output=True, text=True).stdout.strip()

    with (ThreadingTCPServer(("127.0.0.1", 0), UnavailableTransport) as offline,
          ThreadingHTTPServer(("127.0.0.1", 0), FixtureFeed) as server):
        offline.connections = 0
        server.feed_requests = 0
        server.other_requests = []
        server.responses = [None]
        server.appcast = signed_feed(root, sparkle, identifiers[1], server.server_port, secret)
        workers = [Thread(target=service.serve_forever, daemon=True) for service in (offline, server)]
        for worker in workers:
            worker.start()
        try:
            offline_host = make_host(root, "offline", identifiers[0], offline.server_address[1], key, probe)
            run(probe, offline_host, "offline")
            assert offline.connections > 0
            http_host = make_host(root, "http", identifiers[1], server.server_port, key, probe)
            run(probe, http_host, "http")
            assert server.feed_requests >= 3 and not server.other_requests
            requests_before_disk_check = server.feed_requests
            readonly = make_host(root, "source-for-media", identifiers[2], server.server_port, key, probe)
            with read_only_image(root, readonly) as host:
                run(probe, host, "read-only")
            assert server.feed_requests == requests_before_disk_check and not server.other_requests
            count = server.feed_requests
            empty, altered, wrong_bundle, server.appcast = appcast_checks(
                root, sparkle, identifiers[3], server.server_port, key, secret,
                alternate_key, alternate_secret, probe)
            server.responses = [empty, altered, wrong_bundle]
            build14 = make_host(root, "build14", identifiers[3], server.server_port, key, probe,
                                CFBundleVersion="14")
            run(probe, build14, "first-release")
            for build in ("15", "16"):
                host = make_host(root, f"current-{build}", identifiers[3], server.server_port, key, probe,
                                 CFBundleVersion=build)
                run(probe, host, "current")
            assert server.feed_requests == count + 6 and not server.responses and not server.other_requests
            print("PASS: six loopback appcast requests and zero enclosure requests during first-release checks")
        finally:
            for service in (server, offline):
                service.shutdown()
            for worker in workers:
                worker.join()


def stop(signum, frame):
    raise SystemExit(128 + signum)


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: run.py /path/to/pinned/SwiftPM/Sparkle/artifact")
    for event in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(event, stop)
    os.umask(0o077)
    prefix = "local.optiontalk.updatertest.headless." + uuid4().hex
    domains = [prefix + "." + name for name in ("offline", "http", "readonly", "firstrelease")]
    scratch = TemporaryDirectory(prefix="blaaa-headless-", dir="/private/tmp")
    try:
        with scratch as folder:
            print(f"Disposable fixture directory: {folder}", flush=True)
            print(f"Disposable preference namespace: {prefix}", flush=True)
            try:
                checks(Path(folder), Path(sys.argv[1]).resolve(strict=True), domains)
            finally:
                clean_preferences(domains)
    finally:
        assert not Path(scratch.name).exists()
        print("PASS: removed temporary builds, disk images, fixtures, keys, and isolated preferences")
