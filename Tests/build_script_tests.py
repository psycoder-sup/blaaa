"""Exercise bundle replacement safety using fake tools, never a real app or keychain."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
IDENTITY = "A" * 40


class BuildScriptSafetyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=ROOT / "build")
        self.root = Path(self.temp.name)
        for folder in ("scripts", "Resources", "build/swift/release", "tools", "build/OptionTalk.app/Contents/MacOS"):
            (self.root / folder).mkdir(parents=True)
        shutil.copyfile(ROOT / "scripts/build.sh", self.root / "scripts/build.sh")
        (self.root / "Resources/Info.plist").write_text("test plist")
        (self.root / "Package.resolved").write_text("test lockfile")
        embedder = self.root / "scripts/sparkle-bundle.sh"
        embedder.write_text('#!/bin/sh\nmkdir -p "$2/Contents/Frameworks/Sparkle.framework"\n')
        embedder.chmod(0o755)
        self.icon = self.root / "Resources/Blaaa.icns"
        self.icon.write_bytes(b"test icon")
        for language in ("en", "ko"):
            name = f"{language}.lproj"
            shutil.copytree(ROOT / "Resources" / name, self.root / "Resources" / name)
        (self.root / "build/swift/release/OptionTalk").write_text("new executable")
        self.old = self.root / "build/OptionTalk.app/Contents/MacOS/OptionTalk"
        self.old.write_text("existing granted app")
        self.tool("swift", "exit 0")
        self.tool("security", f'[ "$NO_IDENTITY" = 1 ] || echo \'  1) {IDENTITY} "Test identity"\'')
        self.tool("pgrep", 'exit "${PROCESS_STATUS:-1}"')
        self.tool("codesign", '[ "$FAIL_SIGN" = 1 ] && [ "$1" = --force ] && exit 1\n[ "$1" = -d ] && echo "designated => test identity" >&2\nexit 0')
        self.env = dict(os.environ, PATH=str(self.root / "tools") + ":/usr/bin:/bin:/usr/sbin:/sbin", OPTIONTALK_SIGN_IDENTITY=IDENTITY)

    def tearDown(self):
        self.temp.cleanup()

    def tool(self, name, source):
        tool = self.root / "tools" / name
        tool.write_text("#!/bin/sh\n" + source + "\n")
        tool.chmod(0o755)

    def run_build(self, *args, **changes):
        return subprocess.run(["/bin/zsh", str(self.root / "scripts/build.sh"), *args], env=dict(self.env, **changes), capture_output=True, text=True)

    def test_staged_build_waits_until_running_app_quits(self):
        staged = self.run_build("--stage", PROCESS_STATUS="0")
        self.assertEqual(staged.returncode, 0, staged.stderr)
        self.assertEqual(self.old.read_text(), "existing granted app")
        self.assert_preserved(self.run_build("--install-staged", PROCESS_STATUS="0"))
        installed = self.run_build("--install-staged")
        self.assertEqual(installed.returncode, 0, installed.stderr)
        self.assertEqual(self.old.read_text(), "new executable")
        self.assertFalse((self.root / "build/Blaaa.app").exists())

    def test_fresh_build_uses_blaaa_bundle_name(self):
        shutil.rmtree(self.root / "build/OptionTalk.app")
        built = self.run_build()
        self.assertEqual(built.returncode, 0, built.stderr)
        bundle = self.root / "build/Blaaa.app"
        self.assertEqual((bundle / "Contents/MacOS/OptionTalk").read_text(), "new executable")
        self.assertTrue((bundle / "Contents/Frameworks/Sparkle.framework").is_dir())
        for locale in ("en", "ko"):
            source = self.root / f"Resources/{locale}.lproj/Updates.strings"
            packaged = bundle / f"Contents/Resources/{locale}.lproj/Updates.strings"
            self.assertEqual(packaged.read_bytes(), source.read_bytes())
        resolved = self.run_build("--app-path")
        self.assertEqual(resolved.returncode, 0, resolved.stderr)
        self.assertEqual(resolved.stdout.strip(), str(bundle))

    def assert_preserved(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.old.read_text(), "existing granted app")

    def test_missing_pinned_identity_does_not_touch_app(self):
        self.assert_preserved(self.run_build(NO_IDENTITY="1"))

    def test_running_app_is_not_replaced(self):
        self.assert_preserved(self.run_build(PROCESS_STATUS="0"))

    def test_process_inspection_error_does_not_mean_not_running(self):
        self.assert_preserved(self.run_build(PROCESS_STATUS="2"))

    def test_signing_failure_preserves_existing_bundle(self):
        self.assert_preserved(self.run_build(FAIL_SIGN="1"))

    def test_verified_bundle_replaces_old_and_unchanged_build_preserves_it(self):
        first = self.run_build()
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(self.old.read_text(), "new executable")
        backup = self.root / "build/OptionTalk-previous.app/Contents/MacOS/OptionTalk"
        self.assertEqual(backup.read_text(), "existing granted app")
        before = self.old.stat().st_mtime_ns
        second = self.run_build(PROCESS_STATUS="0")
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn("Unchanged signed app preserved", second.stdout)
        self.assertEqual(before, self.old.stat().st_mtime_ns)

    def test_icon_change_is_packaged_and_invalidates_bundle_fingerprint(self):
        first = self.run_build()
        self.assertEqual(first.returncode, 0, first.stderr)
        bundled_icon = self.old.parents[1] / "Resources/Blaaa.icns"
        self.assertEqual(bundled_icon.read_bytes(), self.icon.read_bytes())

        self.icon.write_bytes(b"updated test icon")
        self.assertNotEqual(self.run_build(PROCESS_STATUS="0").returncode, 0)
        self.assertEqual(bundled_icon.read_bytes(), b"test icon")
        updated = self.run_build()
        self.assertEqual(updated.returncode, 0, updated.stderr)
        self.assertEqual(bundled_icon.read_bytes(), self.icon.read_bytes())


    def test_localizations_are_packaged_and_invalidate_bundle_fingerprint(self):
        first = self.run_build()
        self.assertEqual(first.returncode, 0, first.stderr)
        for language in ("en", "ko"):
            for filename in ("Localizable.strings", "InfoPlist.strings"):
                relative = Path("Resources") / f"{language}.lproj" / filename
                bundled = self.old.parents[1] / relative
                self.assertEqual(bundled.read_bytes(), (self.root / relative).read_bytes())

        updated_strings = self.root / "Resources/en.lproj/Localizable.strings"
        before = updated_strings.read_bytes()
        updated_strings.write_text('"menu.settings" = "Updated Settings";\n')
        bundled = self.old.parents[1] / "Resources/en.lproj/Localizable.strings"
        self.assertNotEqual(self.run_build(PROCESS_STATUS="0").returncode, 0)
        self.assertEqual(bundled.read_bytes(), before)
        updated = self.run_build()
        self.assertEqual(updated.returncode, 0, updated.stderr)
        self.assertEqual(bundled.read_bytes(), updated_strings.read_bytes())


if __name__ == "__main__":
    unittest.main()
