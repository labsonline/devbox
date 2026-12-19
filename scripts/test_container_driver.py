# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Unit tests for container-driver.py: argument building only, no container CLI."""

import importlib.util
import unittest
from pathlib import Path

_path = Path(__file__).with_name("container-driver.py")
_spec = importlib.util.spec_from_file_location("container_driver", _path)
driver = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(driver)


class RunArgs(unittest.TestCase):
    def spec(self, **extra):
        base = {"name": "web", "hash": "abc", "image": "img:1"}
        return {**base, **extra}

    def test_minimal_detached(self):
        args = driver.run_args(self.spec(), "img:1", detach=True)
        self.assertEqual(args[:2], ["run", "--name"])
        self.assertIn("-d", args)
        self.assertEqual(args[-1], "img:1")

    def test_one_shot_removes_itself(self):
        args = driver.run_args(self.spec(), "img:1", detach=False)
        self.assertIn("--rm", args)
        self.assertNotIn("-d", args)

    def test_amd64_enables_rosetta(self):
        args = driver.run_args(self.spec(platform="linux/amd64"), "img:1", detach=True)
        self.assertIn("--rosetta", args)
        args = driver.run_args(self.spec(platform="linux/arm64"), "img:1", detach=True)
        self.assertNotIn("--rosetta", args)

    def test_security_and_mounts(self):
        spec = self.spec(
            user="1000:1000",
            cap_drop=["ALL"],
            cap_add=["NET_BIND_SERVICE"],
            read_only=True,
            tmpfs=["/run"],
            volumes=[
                {"source": "data", "target": "/data"},
                {"source": "cfg", "target": "/cfg", "read_only": True},
            ],
        )
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertEqual(args[args.index("--cap-drop") + 1], "ALL")
        self.assertEqual(args[args.index("--cap-add") + 1], "NET_BIND_SERVICE")
        self.assertIn("--read-only", args)
        self.assertIn("data:/data", args)
        self.assertIn("cfg:/cfg:ro", args)

    def test_ports_networks_and_aliases(self):
        spec = self.spec(
            ports=[
                {"internal": 53, "external": 5353, "ip": "127.0.0.1", "protocol": "udp"}
            ],
            networks=[{"name": "svc", "aliases": ["a", "b"]}],
        )
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertIn("127.0.0.1:5353:53/udp", args)
        self.assertIn("svc,alias=a,alias=b", args)

    def test_alias_equal_to_container_name_is_dropped(self):
        spec = self.spec(
            name="nethsm", networks=[{"name": "svc", "aliases": ["nethsm", "hsm"]}]
        )
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertIn("svc,alias=hsm", args)
        self.assertNotIn("svc,alias=nethsm,alias=hsm", args)

    def test_entrypoint_and_command(self):
        spec = self.spec(entrypoint=["/bin/sh", "-c"], command=["echo hi"])
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertEqual(args[args.index("--entrypoint") + 1], "/bin/sh")
        self.assertEqual(args[-2:], ["-c", "echo hi"][-2:])
        self.assertEqual(args[args.index("img:1") + 1 :], ["-c", "echo hi"])


class Helpers(unittest.TestCase):
    def test_hash_is_stable_and_order_independent(self):
        self.assertEqual(
            driver.spec_hash({"a": 1, "b": 2}), driver.spec_hash({"b": 2, "a": 1})
        )
        self.assertNotEqual(driver.spec_hash({"a": 1}), driver.spec_hash({"a": 2}))

    def test_health_command_forms(self):
        self.assertEqual(
            driver.health_command(["CMD", "curl", "-f", "x"]), ["curl", "-f", "x"]
        )
        self.assertEqual(
            driver.health_command(["CMD-SHELL", "test -f /x"]),
            ["sh", "-c", "test -f /x"],
        )
        self.assertEqual(driver.health_command(["NONE"]), [])
        self.assertEqual(driver.health_command([]), [])

    def test_durations(self):
        self.assertEqual(driver.parse_duration("30s", 0), 30.0)
        self.assertEqual(driver.parse_duration("1m30s", 0), 90.0)
        self.assertEqual(driver.parse_duration("500ms", 0), 0.5)
        self.assertEqual(driver.parse_duration(None, 7.0), 7.0)

    def test_dockerfile_copies_with_owner_and_mode(self):
        text = driver.dockerfile(
            "img:1",
            [
                {"target": "/etc/a.conf", "uid": 1, "gid": 2, "mode": "0600"},
                {"target": "/b"},
            ],
        )
        self.assertEqual(
            text.splitlines(),
            ["FROM img:1", "COPY --chown=1:2 t0/ /", "COPY t1/ /"],
        )


class State(unittest.TestCase):
    def test_container_state(self):
        self.assertEqual(
            driver.container_state({"status": {"state": "Running"}}), "running"
        )
        self.assertEqual(driver.container_state({"status": "stopped"}), "stopped")


class Staging(unittest.TestCase):
    def test_stage_upload_modes(self):
        import base64
        import stat
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp) / "t0"
            driver.stage_upload(
                tree,
                {
                    "target": "/etc/app/a.conf",
                    "content_b64": base64.b64encode(b"x").decode(),
                    "mode": "0600",
                },
            )
            self.assertEqual(stat.S_IMODE((tree / "etc/app").stat().st_mode), 0o755)
            self.assertEqual(
                stat.S_IMODE((tree / "etc/app/a.conf").stat().st_mode), 0o600
            )
            self.assertEqual((tree / "etc/app/a.conf").read_bytes(), b"x")


if __name__ == "__main__":
    unittest.main()
