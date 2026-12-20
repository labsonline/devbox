# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Unit tests for container-driver.py: argument building only, no container CLI."""

import importlib.util
import json
import stat
import subprocess
import unittest
from pathlib import Path
from unittest import mock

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

    def test_ipv6_publish_address_is_bracketed(self):
        spec = self.spec(ports=[{"internal": 9998, "external": 9998, "ip": "::1"}])
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertIn("[::1]:9998:9998/tcp", args)

    def test_already_bracketed_publish_address_is_kept(self):
        spec = self.spec(ports=[{"internal": 53, "external": 53, "ip": "[::1]"}])
        args = driver.run_args(spec, "img:1", detach=True)
        self.assertIn("[::1]:53:53/tcp", args)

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

    def test_a_target_outside_the_image_root_is_refused(self):
        import base64
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp) / "t0"
            for target in ("/../../escape", "../escape", "/etc/../../escape"):
                with self.subTest(target=target), self.assertRaises(SystemExit):
                    driver.stage_upload(
                        tree,
                        {
                            "target": target,
                            "content_b64": base64.b64encode(b"x").decode(),
                        },
                    )
            self.assertFalse((Path(tmp) / "escape").exists())


def done(returncode=0, stdout="", stderr=""):
    return subprocess.CompletedProcess([], returncode, stdout, stderr)


class FakeCli:
    """Stands in for `cli`: records calls, answers from a table keyed by the first words."""

    def __init__(self, answers=None):
        self.calls = []
        self.answers = answers or {}

    def __call__(self, *args, check=True, quiet=False, timeout=None):
        self.calls.append(args)
        for prefix, result in self.answers.items():
            if args[: len(prefix)] == prefix:
                if check and result.returncode != 0:
                    raise SystemExit(result.returncode)
                return result
        return done()

    def ran(self, *prefix):
        return any(call[: len(prefix)] == prefix for call in self.calls)


class EnvFile(unittest.TestCase):
    def test_env_goes_in_a_private_file_not_in_arguments(self):
        spec = {"name": "web", "hash": "h", "env": {"B": "2", "A": 'q"=x'}}
        with driver.env_file_for(spec) as path:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertEqual(path.read_text(), 'A=q"=x\nB=2\n')
            args = driver.run_args(spec, "img:1", True, path)
        self.assertEqual(args[args.index("--env-file") + 1], str(path))
        self.assertNotIn("-e", args)
        self.assertFalse(path.exists())

    def test_no_env_means_no_file(self):
        with driver.env_file_for({"name": "web"}) as path:
            self.assertIsNone(path)

    def test_newline_in_a_value_is_refused(self):
        with self.assertRaises(SystemExit):
            with driver.env_file_for({"name": "web", "env": {"A": "x\ny"}}):
                pass

    def test_newline_in_a_key_is_refused(self):
        with self.assertRaises(SystemExit):
            with driver.env_file_for({"name": "web", "env": {"A\nB": "x"}}):
                pass


def result(stdout, stderr, code):
    return subprocess.CompletedProcess([], code, stdout, stderr)


class InspectFailures(unittest.TestCase):
    def inspect(self, result):
        with mock.patch.object(driver, "cli", lambda *a, **k: result):
            return driver.inspect("volume", "v")

    def test_a_missing_object_is_absent(self):
        self.assertIsNone(self.inspect(result("", "Error: notFound", 1)))

    def test_an_unreachable_service_is_an_error_not_an_absence(self):
        down = result(
            "", 'Error: interrupted: "XPC connection error: Connection invalid"', 1
        )
        with self.assertRaises(SystemExit):
            self.inspect(down)


class Durations(unittest.TestCase):
    def test_bad_durations_raise_value_error(self):
        for bad in ("10", "s", "5x", "1..2s"):
            with self.assertRaises(ValueError, msg=bad):
                driver.parse_duration(bad, 0)

    def test_wait_healthy_reports_a_bad_duration_cleanly(self):
        spec = {
            "name": "web",
            "wait_timeout": "soon",
            "healthcheck": {"test": ["CMD", "true"]},
        }
        with self.assertRaises(SystemExit) as raised:
            driver.wait_healthy(spec)
        self.assertEqual(raised.exception.code, 2)


class DerivedImages(unittest.TestCase):
    def test_tag_changes_with_the_base_image_and_platform(self):
        base = {"image": "a:1", "uploads": [{"target": "/x"}]}
        tag = driver.derived_image_tag("web", base)
        self.assertNotEqual(
            tag, driver.derived_image_tag("web", {**base, "image": "a:2"})
        )
        self.assertNotEqual(
            tag, driver.derived_image_tag("web", {**base, "platform": "linux/amd64"})
        )
        self.assertNotEqual(
            tag, driver.derived_image_tag("web", {**base, "image_revision": "r2"})
        )
        self.assertEqual(tag, driver.derived_image_tag("web", dict(base)))

    def test_old_derived_images_are_pruned(self):
        listing = json.dumps(
            [
                {"configuration": {"name": "docker.io/library/tf-web:old"}},
                {"configuration": {"name": "tf-web:keep"}},
                {"configuration": {"name": "tf-webby:other"}},
            ]
        )
        fake = FakeCli({("image", "list"): done(stdout=listing)})
        with mock.patch.object(driver, "cli", fake):
            driver.prune_derived_images("web", keep="tf-web:keep")
        self.assertTrue(fake.ran("image", "delete", "docker.io/library/tf-web:old"))
        self.assertFalse(fake.ran("image", "delete", "tf-web:keep"))
        self.assertFalse(fake.ran("image", "delete", "tf-webby:other"))


class Converge(unittest.TestCase):
    def test_volume_owner_is_repaired_when_it_exists(self):
        fake = FakeCli({("volume", "inspect"): done(stdout='[{"name": "v"}]')})
        spec = {"name": "v", "owner": "65532:65532", "chown_image": "img:1"}
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_volume(spec)
        self.assertFalse(fake.ran("volume", "create"))
        self.assertTrue(fake.ran("run", "--rm"))

    def test_network_is_created_only_when_missing(self):
        fake = FakeCli({("network", "inspect"): done(stdout='[{"name": "n"}]')})
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_network({"name": "n"})
        self.assertFalse(fake.ran("network", "create"))
        fake = FakeCli({("network", "inspect"): done(returncode=1)})
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_network({"name": "n", "subnet": "192.0.2.0/24"})
        self.assertTrue(fake.ran("network", "create", "--subnet", "192.0.2.0/24"))

    def test_matching_running_container_is_kept(self):
        spec = {"name": "web", "image": "img:1", "wait": False}
        digest = driver.spec_hash({k: v for k, v in spec.items()})
        entry = {
            "status": "running",
            "configuration": {"labels": {driver.HASH_LABEL: digest}},
        }
        fake = FakeCli({("inspect", "web"): done(stdout=json.dumps([entry]))})
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_container(dict(spec))
        self.assertFalse(fake.ran("run"))

    def test_changed_container_is_replaced(self):
        entry = {
            "status": "running",
            "configuration": {"labels": {driver.HASH_LABEL: "stale"}},
        }
        fake = FakeCli({("inspect", "web"): done(stdout=json.dumps([entry]))})
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_container(
                {"name": "web", "image": "img:1", "wait": False, "env": {"K": "v"}}
            )
        self.assertTrue(fake.ran("stop", "web"))
        run = next(call for call in fake.calls if call[0] == "run")
        self.assertIn("--env-file", run)
        self.assertNotIn("K=v", run)

    def test_wait_false_skips_the_health_wait(self):
        fake = FakeCli()
        with mock.patch.object(driver, "cli", fake):
            driver.wait_healthy(
                {"name": "web", "wait": False, "healthcheck": {"test": ["CMD", "true"]}}
            )
        self.assertEqual(fake.calls, [])

    def test_exited_container_fails_fast(self):
        entry = {"status": "stopped"}
        fake = FakeCli(
            {
                ("exec",): done(returncode=1),
                ("inspect", "web"): done(stdout=json.dumps([entry])),
            }
        )
        spec = {
            "name": "web",
            "wait_timeout": "60s",
            "healthcheck": {"test": ["CMD", "true"], "interval": "1s"},
        }
        with mock.patch.object(driver, "cli", fake), mock.patch.object(
            driver.time, "sleep"
        ):
            with self.assertRaises(SystemExit):
                driver.wait_healthy(spec)

    def test_a_hung_probe_counts_as_a_failure(self):
        expired = subprocess.TimeoutExpired(["container"], 1)
        with mock.patch.object(driver.subprocess, "run", side_effect=expired):
            result = driver.cli("exec", "web", "true", check=False, timeout=1)
        self.assertEqual(result.returncode, 124)

    def test_healthy_container_returns(self):
        fake = FakeCli({("exec",): done()})
        spec = {"name": "web", "healthcheck": {"test": ["CMD", "true"]}}
        with mock.patch.object(driver, "cli", fake), mock.patch.object(
            driver.time, "sleep"
        ):
            driver.wait_healthy(spec)

    def test_destroy_skips_a_missing_network(self):
        fake = FakeCli({("network", "inspect"): done(returncode=1)})
        with mock.patch.object(driver, "cli", fake):
            driver.destroy("network", {"name": "n"})
        self.assertFalse(fake.ran("network", "delete"))

    def test_destroy_fails_when_the_delete_fails(self):
        fake = FakeCli(
            {
                ("network", "inspect"): done(stdout='[{"name": "n"}]'),
                ("network", "delete"): done(returncode=1, stderr="in use"),
            }
        )
        with mock.patch.object(driver, "cli", fake):
            with self.assertRaises(SystemExit):
                driver.destroy("network", {"name": "n"})


class Uploads(unittest.TestCase):
    def test_upload_without_owner_has_no_chown(self):
        text = driver.dockerfile("img:1", [{"target": "/b", "uid": None, "gid": None}])
        self.assertEqual(text.splitlines(), ["FROM img:1", "COPY t0/ /"])


MANIFEST = """apiVersion: v1
kind: Pod
spec:
  containers:
  - command:
    - kube-apiserver
    - --advertise-address=192.168.64.49
    - --allow-privileged=true
    volumeMounts:
    - mountPath: /etc/ssl/certs
      name: ca-certs
      readOnly: true
  volumes:
  - hostPath:
      path: /etc/ssl/certs
      type: DirectoryOrCreate
    name: ca-certs
"""


class ClusterArgs(unittest.TestCase):
    def test_minimal(self):
        self.assertEqual(
            driver.cluster_args({"name": "dev"}), ["cluster", "create", "--name", "dev"]
        )

    def test_sizing_cni_workers_and_store(self):
        args = driver.cluster_args(
            {
                "name": "dev",
                "cpus": 4,
                "memory": "8g",
                "node_image": "kindest/node:v1",
                "cni_none": True,
                "scheme": "http",
                "max_concurrent_downloads": 5,
                "shared_image_store": True,
                "workers": [{"count": 2, "cpus": 2, "memory": "4g"}, {}],
            }
        )
        self.assertEqual(args[args.index("--cpus") + 1], "4")
        self.assertEqual(args[args.index("--cni") + 1], "NONE")
        self.assertEqual(args[args.index("--scheme") + 1], "http")
        self.assertIn("--shared-image-store", args)
        groups = [args[i + 1] for i, a in enumerate(args) if a == "--workers"]
        self.assertEqual(groups, ["count=2,cpus=2,memory=4g", "count=1"])

    def test_unset_options_are_left_out(self):
        args = driver.cluster_args({"name": "dev", "cpus": None, "cni_none": False})
        self.assertNotIn("--cpus", args)
        self.assertNotIn("--cni", args)

    def test_kubeconfig_env_isolates_default_config(self):
        self.assertEqual(
            driver.kubeconfig_env({"kubeconfig": "kubeconfig.yaml"}),
            {"KUBECONFIG": "kubeconfig.yaml"},
        )


class ApiServerManifest(unittest.TestCase):
    FLAGS = [("service-node-port-range", "1-32767")]

    def test_flag_is_added_after_the_command(self):
        out = driver.patch_apiserver_manifest(MANIFEST, self.FLAGS, audit=False)
        lines = out.splitlines()
        index = lines.index("    - kube-apiserver")
        self.assertEqual(lines[index + 1], "    - --service-node-port-range=1-32767")
        self.assertNotIn("audit-policies", out)

    def test_patch_is_idempotent(self):
        once = driver.patch_apiserver_manifest(MANIFEST, self.FLAGS, audit=True)
        twice = driver.patch_apiserver_manifest(once, self.FLAGS, audit=True)
        self.assertEqual(once, twice)

    def test_audit_adds_mounts_and_volumes(self):
        out = driver.patch_apiserver_manifest(MANIFEST, [], audit=True)
        self.assertEqual(out.count("name: audit-policies"), 2)
        self.assertEqual(out.count("name: audit-logs"), 2)
        self.assertIn(
            "    volumeMounts:\n    - mountPath: /etc/kubernetes/policies", out
        )
        self.assertIn(
            "  volumes:\n  - hostPath:\n      path: /etc/kubernetes/policies", out
        )

    def test_existing_flag_is_not_duplicated(self):
        text = MANIFEST.replace(
            "    - --allow-privileged=true",
            "    - --service-node-port-range=30000-32000\n    - --allow-privileged=true",
        )
        out = driver.patch_apiserver_manifest(text, self.FLAGS, audit=False)
        self.assertEqual(out.count("service-node-port-range"), 1)

    def test_nothing_requested_changes_nothing(self):
        self.assertEqual(
            driver.patch_apiserver_manifest(MANIFEST, [], audit=False), MANIFEST
        )

    def test_flags_from_spec(self):
        self.assertEqual(driver.apiserver_flags({}), [])
        flags = driver.apiserver_flags(
            {"audit_policy": "/p", "service_node_port_range": "1-32767"}
        )
        self.assertEqual(
            [key for key, _ in flags],
            ["audit-log-path", "audit-policy-file", "service-node-port-range"],
        )


class NodeResolver(unittest.TestCase):
    CONF = "nameserver 192.168.64.1\ndomain cn.example.io\n"

    def test_upstream_skips_loopback(self):
        self.assertEqual(driver.first_upstream(self.CONF), "192.168.64.1")
        self.assertEqual(
            driver.first_upstream("nameserver 127.0.0.1\n" + self.CONF), "192.168.64.1"
        )
        self.assertEqual(driver.first_upstream("nameserver 127.0.0.53\n"), "")

    def test_local_resolver_goes_first_once(self):
        once = driver.prefer_local_resolver(self.CONF)
        self.assertEqual(once.splitlines()[0], "nameserver 127.0.0.1")
        self.assertEqual(driver.prefer_local_resolver(once), once)
        self.assertIn("domain cn.example.io", once)


if __name__ == "__main__":
    unittest.main()
