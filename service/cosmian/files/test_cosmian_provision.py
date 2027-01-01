# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Runs cosmian-provision.sh against a fake curl that answers like a NetHSM."""

import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import unittest

SCRIPT = pathlib.Path(__file__).with_name("cosmian-provision.sh")

FAKE_CURL = """
import os, sys
args = sys.argv[1:]
url = next(a for a in args if a.startswith("https://"))
path = url.split("/api/v1/", 1)[1]
body = sys.stdin.read() if "@-" in args else ""
with open(os.environ["CURL_LOG"], "a") as log:
    log.write(path + " " + " ".join(args) + body.replace(chr(10), " ") + chr(10))
state = os.environ["NETHSM_STATE"]
if path == "health/alive" and state == "Operational":
    sys.exit(22)  # 412
if path == "health/state":
    print('{"state": "%s"}' % state)
if path == "keys/cosmian-kek":
    sys.exit(22)  # not created yet
"""


class ProvisionTests(unittest.TestCase):
    def run_script(self, state: str) -> list[str]:
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            curl = root / "curl"
            curl.write_text(f"#!{sys.executable}\n{FAKE_CURL}")
            curl.chmod(0o755)
            env = {
                "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                "TMPDIR": directory,
                "CURL_LOG": str(root / "log"),
                "NETHSM_STATE": state,
                "NETHSM_AUTO_UNLOCK": "true",
                "NETHSM_UNLOCK_PASSPHRASE": "unlock-passphrase",
                "NETHSM_ADMIN_PASSPHRASE": "admin-passphrase",
                "NETHSM_OPERATOR_PASSPHRASE": "operator-passphrase",
            }
            with subprocess.Popen(
                ["sh", str(SCRIPT)], env=env, stdout=subprocess.PIPE, text=True
            ) as process:
                watchdog = threading.Timer(15, process.kill)
                watchdog.start()
                try:
                    finished = any("Finished provisioning!" in line for line in process.stdout)
                finally:
                    watchdog.cancel()
                    process.kill()
            self.assertTrue(finished, f"provisioning did not finish from {state}")
            return (root / "log").read_text().splitlines()

    def test_finishes_from_every_state(self) -> None:
        for state in ("Unprovisioned", "Locked", "Operational"):
            with self.subTest(state=state):
                calls = self.run_script(state)
                paths = [call.split(" ", 1)[0] for call in calls]
                self.assertEqual("provision" in paths, state == "Unprovisioned")
                self.assertEqual("unlock" in paths, state == "Locked")

    def test_key_request_has_no_label(self) -> None:
        calls = self.run_script("Unprovisioned")
        generate = next(call for call in calls if call.startswith("keys/generate "))
        self.assertNotIn("label", generate)


if __name__ == "__main__":
    unittest.main()
