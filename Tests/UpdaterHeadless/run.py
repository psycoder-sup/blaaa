#!/usr/bin/env python3
from contextlib import contextmanager
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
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
            if self.server.feed_requests == 1:
                self.send_error(404)
            else:
                self.send_response(200)
                self.send_header("Content-Type", "application/rss+xml")
                self.send_header("Content-Length", str(len(self.server.appcast)))
                self.end_headers()
                self.wfile.write(self.server.appcast)
        else:
            self.server.other_requests.append(self.path)
            self.send_error(404)

    def log_message(self, format, *args):
        pass


def make_host(root, name, bundle_id, port, key, executable):
    host = root / name / "Fixture.app"
    macos = host / "Contents/MacOS"
    macos.mkdir(parents=True)
    shutil.copy2(executable, macos / "probe")
    info = plistlib.loads((REPO / "Resources/Info.plist").read_bytes())
    info.update(CFBundleIdentifier=bundle_id, CFBundleName="Blaaa Headless Fixture",
                CFBundleExecutable="probe", SUFeedURL=f"http://127.0.0.1:{port}/appcast.xml",
                SUPublicEDKey=key, SUEnableAutomaticChecks=False,
                NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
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

    with (ThreadingTCPServer(("127.0.0.1", 0), UnavailableTransport) as offline,
          ThreadingHTTPServer(("127.0.0.1", 0), FixtureFeed) as server):
        offline.connections = 0
        server.feed_requests = 0
        server.other_requests = []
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
    domains = [prefix + "." + name for name in ("offline", "http", "readonly")]
    with TemporaryDirectory(prefix="blaaa-headless-", dir="/private/tmp") as folder:
        try:
            checks(Path(folder), Path(sys.argv[1]).resolve(strict=True), domains)
        finally:
            clean_preferences(domains)
    assert not Path(folder).exists()
    print("PASS: removed temporary builds, disk image, fixtures, key, and isolated preferences")
