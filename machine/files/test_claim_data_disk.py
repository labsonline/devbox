# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for claim-data-disk.sh. Stub tools stand in for LVM and util-linux.

Run from this directory: uv run --python 3.14 python -I -m unittest
"""

import shutil
import subprocess  # nosec B404 - the tests run the script under test
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "claim-data-disk.sh"
BASH = shutil.which("bash") or "/bin/bash"
DISK = "/dev/sdb"


class ClaimDataDiskTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="claim-data-disk-test."))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.log = self.tmp / "log"

    def stub(self, name: str, body: str = "") -> None:
        path = self.tmp / name
        path.write_text(f'#!{BASH}\necho "{name} $*" >>"{self.log}"\n{body}\n')
        path.chmod(0o755)

    def run_script(
        self,
        vgs: str = "exit 5",
        wipefs: str = "",
        lsblk: str = "echo sdb",
        args: tuple[str, ...] = (DISK,),
    ) -> subprocess.CompletedProcess[str]:
        self.stub("vgs", vgs)
        self.stub("wipefs", wipefs)
        self.stub("lsblk", lsblk)
        self.stub("pvcreate")
        self.stub("vgcreate")
        return subprocess.run(  # nosec B603 - fixed interpreter and script path
            [BASH, str(SCRIPT), *args],
            env={"PATH": str(self.tmp)},
            capture_output=True,
            text=True,
            check=False,
        )

    def writes(self) -> list[str]:
        calls = self.log.read_text().splitlines() if self.log.exists() else []
        return [c for c in calls if c.startswith(("pvcreate", "vgcreate"))]

    def assert_refused(self, result: subprocess.CompletedProcess[str]) -> None:
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.writes(), [])

    def test_a_blank_disk_is_claimed(self) -> None:
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.writes(), [f"pvcreate {DISK}", f"vgcreate openebs-vg {DISK}"]
        )

    def test_an_existing_volume_group_is_left_alone(self) -> None:
        result = self.run_script(vgs="exit 0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.writes(), [])

    def test_a_disk_with_a_signature_is_refused(self) -> None:
        self.assert_refused(self.run_script(wipefs="echo '0x438 ext4'"))

    def test_a_disk_with_partitions_is_refused(self) -> None:
        self.assert_refused(self.run_script(lsblk="echo sdb; echo sdb1"))

    def test_a_failing_signature_probe_is_not_taken_as_blank(self) -> None:
        self.assert_refused(self.run_script(wipefs="exit 1"))

    def test_a_missing_device_is_refused(self) -> None:
        self.assert_refused(self.run_script(lsblk="exit 32"))

    def test_a_device_argument_is_required(self) -> None:
        result = self.run_script(args=())
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.writes(), [])


if __name__ == "__main__":
    unittest.main()
