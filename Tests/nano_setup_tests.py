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
        self.root = Path(temp.name)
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
        fake_mv = self.root / "mv"
        fake_mv.write_text("""#!/bin/zsh
if [[ "${FAILURE:-}" == publish && "${@[-1]}" == */current ]]; then exit 73; fi
/bin/mv "$@"
""")
        fake_mv.chmod(0o755)

    def run_setup(self, failure="", *, explicit=False):
        return subprocess.run(
            [str(self.script), *([str(self.install)] if explicit else [])],
            env={**os.environ, "PATH": f"{self.root}:{os.environ['PATH']}",
                 "BLAAA_NANO_MODEL_DIR": str(self.root / "unused" if explicit else self.install),
                 "FAILURE": failure},
            text=True, capture_output=True, timeout=15,
        )

    def active(self):
        return (self.install / "current").resolve(strict=True)

    def assert_complete(self, directory):
        for file in FILES:
            self.assertEqual((directory / file).read_text(), file)

    def test_first_install_publishes_only_after_validation(self):
        for failure in ("interrupted", "corrupt", "publish"):
            with self.subTest(failure=failure):
                result = self.run_setup(failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(os.path.lexists(self.install / "current"))
                self.assertFalse((self.install / "vocab.json").exists())
        result = self.run_setup(explicit=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_complete(self.active())
        self.assertFalse((self.root / "unused").exists())

    def test_legacy_and_active_readers_keep_complete_generations(self):
        for file in FILES:
            old = self.install / file
            old.parent.mkdir(parents=True, exist_ok=True)
            old.write_text(f"old {file}")

        for failure in ("interrupted", "corrupt", "publish"):
            with self.subTest(failure=failure):
                self.assertNotEqual(self.run_setup(failure).returncode, 0)
                self.assertFalse(os.path.lexists(self.install / "current"))
                for file in FILES:
                    self.assertEqual((self.install / file).read_text(), f"old {file}")

        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        pinned_reader = self.active()
        for failure in ("interrupted", "corrupt", "publish"):
            with self.subTest(failure=failure):
                self.assertNotEqual(self.run_setup(failure).returncode, 0)
                self.assertEqual(self.active(), pinned_reader)
                self.assert_complete(pinned_reader)

        damaged = pinned_reader / FILES[4]
        damaged.write_text("damaged")
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual(self.active(), pinned_reader)
        self.assert_complete(self.active())
        self.assertEqual(damaged.read_text(), "damaged")
        for file in FILES:
            self.assertEqual((self.install / file).read_text(), f"old {file}")


if __name__ == "__main__":
    unittest.main()
