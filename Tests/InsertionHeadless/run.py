#!/usr/bin/env python3
"""Compile production clipboard code with private-memory, offscreen checks only."""
from pathlib import Path
import os
import shutil
import signal
import subprocess
import tempfile

def interrupted(signum, frame):
    raise SystemExit(128 + signum)
signal.signal(signal.SIGINT, interrupted)
signal.signal(signal.SIGTERM, interrupted)

def run(args, **kwargs):
    child = subprocess.Popen(args, start_new_session=True, **kwargs)
    try:
        code = child.wait(timeout=90)
        if code:
            raise subprocess.CalledProcessError(code, args)
    finally:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait()
        try:
            os.killpg(child.pid, 0)
        except ProcessLookupError:
            print(f"GROUP verified absent {child.pid}")

repo = Path(__file__).resolve().parents[2]
root = Path(tempfile.mkdtemp(prefix="blaaa-recovery-checks-", dir="/private/tmp"))
try:
    env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(root / "modules"), TMPDIR=str(root))
    # Compile the real core module separately; no SwiftPM downloads or user apps.
    run(["xcrun", "swiftc", "-emit-module", "-emit-library", "-module-name", "OptionTalkCore",
                    "-module-cache-path", str(root / "modules"),
                    str(repo / "Sources/OptionTalkCore/Session.swift"), "-o", str(root / "libOptionTalkCore.dylib")],
                   cwd=root, env=env)
    run(["xcrun", "swiftc", "-emit-module", "-emit-library", "-module-name", "BlaaaCompanionLink",
         "-module-cache-path", str(root / "modules"),
         *map(str, sorted((repo / "Sources/BlaaaCompanionLink").glob("*.swift"))),
         "-o", str(root / "libBlaaaCompanionLink.dylib")], cwd=root, env=env)
    run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path", str(root / "modules"),
                    "-I", str(root), "-L", str(root), "-lOptionTalkCore", "-lBlaaaCompanionLink", "-Xlinker", "-rpath", "-Xlinker", str(root),
                    str(repo / "Sources/OptionTalk/Insertion.swift"),
                    str(repo / "Sources/OptionTalk/ClipboardRecovery.swift"),
                    str(repo / "Sources/OptionTalk/InsertionDiagnostics.swift"), str(Path(__file__).with_name("Checks.swift")),
                    "-o", str(root / "checks")], env=env)
    run([str(root / "checks")], env=env)
finally:
    shutil.rmtree(root)
    assert not root.exists()
    print(f"CLEANUP verified absent {root}")
