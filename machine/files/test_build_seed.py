# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for build-seed.sh. Stub tools stand in for xorriso, mtools and hdiutil.

Run from this directory: uv run --python 3.14 python -I -m unittest
"""

import os
import shutil
import stat
import subprocess  # nosec B404 - the tests run the script under test
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "build-seed.sh"
BASH = shutil.which("bash") or "/bin/bash"
# The script needs these on its private PATH; the tests add the stubs they want.
BASE_TOOLS = ("cp", "mv", "rm", "mkdir", "mktemp", "chmod", "dirname")
FLOPPY = 1440 * 1024

# Each stub records its arguments in $LOG, and the ones that build an image write a file.
STUBS = {
    "xorriso": """
import os, sys
args = sys.argv[1:]
open(os.environ["LOG"], "a").write("xorriso " + " ".join(args) + "\\n")
open(args[args.index("-output") + 1], "wb").write(b"iso")
""",
    "mformat": """
import os, sys
args = sys.argv[1:]
open(os.environ["LOG"], "a").write("mformat " + " ".join(args) + "\\n")
open(args[args.index("-i") + 1], "wb").write(b"\\0" * 1440 * 1024)
""",
    "mcopy": """
import os, sys
args = sys.argv[1:]
open(os.environ["LOG"], "a").write("mcopy " + " ".join(args) + "\\n")
sys.exit(1 if os.environ.get("FAIL_MCOPY") else 0)
""",
    "hdiutil": """
import os, sys
args = sys.argv[1:]
open(os.environ["LOG"], "a").write("hdiutil " + " ".join(args) + "\\n")
if args[0] == "create":
    open(args[args.index("-o") + 1] + ".dmg", "wb").write(b"\\0" * 1440 * 1024)
elif args[0] == "attach" and os.environ.get("READONLY_MOUNT"):
    os.chmod(args[args.index("-mountpoint") + 1], 0o500)
""",
}


class BuildSeedTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="build-seed-test."))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name in BASE_TOOLS:
            (self.bin / name).symlink_to(shutil.which(name) or f"/bin/{name}")
        self.log = self.tmp / "log"
        self.seed = self.tmp / "seed"
        self.seed.mkdir()
        (self.seed / "user-data").write_text("#cloud-config\n")
        (self.seed / "meta-data").write_text("instance-id: i-1\n")
        self.out = self.tmp / "out" / "seed"

    def stub(self, *names: str) -> None:
        for name in names:
            # A bash wrapper, because the interpreter path may hold spaces and cannot be a shebang.
            body = self.tmp / f"{name}.py"
            body.write_text(STUBS[name])
            path = self.bin / name
            path.write_text(f'#!{BASH}\nexec "{sys.executable}" "{body}" "$@"\n')
            path.chmod(0o755)

    def run_script(
        self, fmt: str | None, extra: dict[str, str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        env = {"PATH": str(self.bin), "LOG": str(self.log), "HOME": str(self.tmp)}
        env["SEED_DIR"] = str(self.seed)
        env["SEED_FILE"] = str(self.out) + (f".{fmt}" if fmt else "")
        if fmt:
            env["SEED_FORMAT"] = fmt
        env.update(extra or {})
        return subprocess.run(  # nosec B603 - fixed interpreter and script path
            [BASH, str(SCRIPT)], env=env, capture_output=True, text=True, check=False
        )

    def calls(self) -> list[str]:
        return self.log.read_text().splitlines() if self.log.exists() else []

    def leftovers(self) -> list[str]:
        return [p.name for p in self.out.parent.glob(".seed-build.*")]

    def test_help_exits_zero(self) -> None:
        result = subprocess.run(  # nosec B603
            [BASH, str(SCRIPT), "--help"], capture_output=True, text=True, check=False
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("SEED_FORMAT", result.stderr)

    def test_missing_variables_exit_two(self) -> None:
        result = subprocess.run(  # nosec B603
            [BASH, str(SCRIPT)],
            env={"PATH": str(self.bin)},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 2)

    def test_invalid_format_exits_two(self) -> None:
        self.stub("mformat", "mcopy")
        for fmt in ("", "floppy", "ISO"):
            with self.subTest(fmt=fmt):
                result = self.run_script(None, {"SEED_FORMAT": fmt})
                self.assertEqual(result.returncode, 2)
                self.assertIn("SEED_FORMAT must be iso or img", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_img_with_mtools(self) -> None:
        self.stub("mformat", "mcopy")
        result = self.run_script("img")
        self.assertEqual(result.returncode, 0, result.stderr)
        image = Path(f"{self.out}.img")
        self.assertEqual(image.stat().st_size, FLOPPY)
        self.assertEqual(stat.S_IMODE(image.stat().st_mode), 0o600)
        self.assertEqual(self.leftovers(), [])
        mformat, mcopy = self.calls()
        self.assertIn("-f 1440", mformat)
        self.assertIn("-v cidata", mformat)
        self.assertTrue(mformat.endswith("::"))
        self.assertTrue(mcopy.endswith(" ::"))

    def test_img_copies_only_files_that_exist(self) -> None:
        self.stub("mformat", "mcopy")
        self.assertEqual(self.run_script("img").returncode, 0)
        copied = self.calls()[1]
        self.assertIn("user-data", copied)
        self.assertIn("meta-data", copied)
        self.assertNotIn("network-config", copied)

        (self.seed / "network-config").write_text("version: 2\n")
        self.log.unlink()
        self.assertEqual(self.run_script("img").returncode, 0)
        self.assertIn("network-config", self.calls()[1])

    def test_img_too_big_fails_and_keeps_the_previous_image(self) -> None:
        self.stub("mformat", "mcopy")
        self.assertEqual(self.run_script("img").returncode, 0)
        image = Path(f"{self.out}.img")
        image.write_bytes(b"previous")

        result = self.run_script("img", {"FAIL_MCOPY": "1"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("do not fit on a 1440 KiB floppy", result.stderr)
        self.assertEqual(image.read_bytes(), b"previous")
        self.assertEqual(self.leftovers(), [])

    def test_img_with_hdiutil_fallback(self) -> None:
        self.stub("hdiutil")
        result = self.run_script("img")
        self.assertEqual(result.returncode, 0, result.stderr)
        image = Path(f"{self.out}.img")
        self.assertEqual(image.stat().st_size, FLOPPY)
        self.assertEqual(stat.S_IMODE(image.stat().st_mode), 0o600)
        verbs = [call.split()[0:2] for call in self.calls()]
        self.assertEqual([v[1] for v in verbs], ["create", "attach", "detach"])
        self.assertIn("-volname CIDATA", self.calls()[0])
        self.assertIn("-layout NONE", self.calls()[0])
        self.assertEqual(self.leftovers(), [])

    def test_img_hdiutil_failure_still_detaches(self) -> None:
        self.stub("hdiutil")
        result = self.run_script("img", {"READONLY_MOUNT": "1"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("do not fit", result.stderr)
        self.assertEqual(self.calls()[-1].split()[1], "detach")
        self.assertFalse(Path(f"{self.out}.img").exists())
        self.assertEqual(self.leftovers(), [])

    def test_img_without_a_tool_fails(self) -> None:
        result = self.run_script("img")
        self.assertEqual(result.returncode, 1)
        self.assertIn("no floppy image tool found", result.stderr)
        self.assertEqual(self.leftovers(), [])

    def test_iso_with_xorriso(self) -> None:
        self.stub("xorriso")
        result = self.run_script("iso")
        self.assertEqual(result.returncode, 0, result.stderr)
        iso = Path(f"{self.out}.iso")
        self.assertEqual(stat.S_IMODE(iso.stat().st_mode), 0o600)
        self.assertIn("-volid cidata", self.calls()[0])
        self.assertEqual(self.leftovers(), [])

    def test_iso_without_a_tool_fails(self) -> None:
        result = self.run_script("iso")
        self.assertEqual(result.returncode, 1)
        self.assertIn("no ISO tool found", result.stderr)
        self.assertEqual(self.leftovers(), [])

    def test_directory_of_the_target_is_created(self) -> None:
        self.stub("xorriso")
        self.assertFalse(self.out.parent.exists())
        self.assertEqual(self.run_script("iso").returncode, 0)
        self.assertTrue(self.out.parent.is_dir())
        self.assertEqual(os.listdir(self.out.parent), ["seed.iso"])


if __name__ == "__main__":
    unittest.main()
