import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/setup-nano-model.sh"
FILES = [
    f"{model}.mlmodelc/{file}"
    for model in ("cohere_encoder_v3", "cohere_decoder_cache_external_v4")
    for file in ("analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin")
] + ["vocab.json"]


class NanoSetupTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.install = self.root / "model path"
        self.script = self.root / SCRIPT.name
        shutil.copy2(SCRIPT, self.script)
        (self.root / "nano-model.sha256").write_text("".join(
            f"{hashlib.sha256(name.encode()).hexdigest()}  {name}\n" for name in FILES
        ))
        fake_curl = self.root / "curl"
        fake_curl.write_text("""#!/bin/zsh
set -eu
while [[ "$1" != https://* ]]; do shift; done
file="${1#*/q8/}"
[[ "$2" == -o ]]
if [[ "${FAILURE:-}" == interrupted && "$file" == vocab.json ]]; then
    print -rn partial > "$3"
    kill -TERM "$PPID"
    exit 28
fi
if [[ "${FAILURE:-}" == corrupt && "$file" == */weights/weight.bin ]]; then
    print -rn corrupt > "$3"
    exit 0
fi
print -rn -- "$file" > "$3"
""")
        fake_curl.chmod(0o755)
        fake_ln = self.root / "ln"
        fake_ln.write_text("""#!/bin/zsh
if [[ "${FAILURE:-}" == link ]]; then exit 72; fi
exec /bin/ln "$@"
""")
        fake_ln.chmod(0o755)
        fake_mv = self.root / "mv"
        fake_mv.write_text("""#!/bin/zsh
set -eu
active="${@[-1]}"
if [[ "$active" != */current ]]; then exec /bin/mv "$@"; fi
case "${FAILURE:-}" in
    publish) exit 73 ;;
    before_rename) kill -TERM "$PPID"; exit 73 ;;
    after_rename)
        /bin/mv "$@"
        readlink "$active" > "$PINNED_GENERATION"
        FAILURE= "$SETUP_SCRIPT" "${active:h}"
        kill -TERM "$PPID"
        ;;
    *) exec /bin/mv "$@" ;;
esac
""")
        fake_mv.chmod(0o755)

    def run_setup(self, failure="", *, explicit=False):
        return subprocess.run(
            [str(self.script), *([str(self.install)] if explicit else [])],
            env={**os.environ, "PATH": f"{self.root}:{os.environ['PATH']}",
                 "BLAAA_NANO_MODEL_DIR": str(self.root / "unused" if explicit else self.install),
                 "FAILURE": failure, "SETUP_SCRIPT": str(self.script),
                 "PINNED_GENERATION": str(self.root / "pinned")},
            text=True, capture_output=True, timeout=15,
        )

    def active(self):
        return (self.install / "current").resolve(strict=True)

    def generations(self):
        return set((self.install / ".revisions").iterdir())

    def assert_complete(self, directory):
        for file in FILES:
            self.assertEqual((directory / file).read_text(), file)

    def test_first_install_publishes_only_after_validation(self):
        for failure in ("interrupted", "corrupt", "link", "publish", "before_rename"):
            with self.subTest(failure=failure):
                result = self.run_setup(failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(os.path.lexists(self.install / "current"))
                self.assertFalse((self.install / "vocab.json").exists())
                self.assertEqual(self.generations(), set())
        result = self.run_setup(explicit=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_complete(self.active())
        self.assertFalse((self.root / "unused").exists())

    def test_legacy_and_active_readers_keep_complete_generations(self):
        for file in FILES:
            old = self.install / file
            old.parent.mkdir(parents=True, exist_ok=True)
            old.write_text(f"old {file}")

        for failure in ("interrupted", "corrupt", "link", "publish", "before_rename"):
            with self.subTest(failure=failure):
                self.assertNotEqual(self.run_setup(failure).returncode, 0)
                self.assertFalse(os.path.lexists(self.install / "current"))
                self.assertEqual(self.generations(), set())
                for file in FILES:
                    self.assertEqual((self.install / file).read_text(), f"old {file}")

        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        pinned_reader = self.active()
        unrelated = pinned_reader.parent / "unrelated"
        unrelated.mkdir()
        for failure in ("interrupted", "corrupt", "link", "publish", "before_rename"):
            with self.subTest(failure=failure):
                self.assertNotEqual(self.run_setup(failure).returncode, 0)
                self.assertEqual(self.active(), pinned_reader)
                self.assert_complete(pinned_reader)
                self.assertEqual(self.generations(), {pinned_reader, unrelated})

        damaged = pinned_reader / FILES[4]
        damaged.write_text("damaged")
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual(self.active(), pinned_reader)
        self.assert_complete(self.active())
        self.assertEqual(damaged.read_text(), "damaged")
        for file in FILES:
            self.assertEqual((self.install / file).read_text(), f"old {file}")

    def test_interrupt_at_publication_preserves_superseded_generation(self):
        result = self.run_setup("after_rename")
        self.assertEqual(result.returncode, 143, result.stderr)
        pinned = self.install / (self.root / "pinned").read_text().strip()
        current = self.active()
        self.assertNotEqual(current, pinned)
        self.assertEqual(self.generations(), {pinned, current})
        self.assert_complete(pinned)
        self.assert_complete(current)


if __name__ == "__main__":
    unittest.main()
