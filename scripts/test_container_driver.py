# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Unit tests for container-driver.py: argument building only, no container CLI."""

import importlib.util
import io
import json
import os
import stat
import subprocess
import tempfile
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
        with (
            mock.patch.object(driver, "cli", fake),
            mock.patch.object(driver.time, "sleep"),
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
        with (
            mock.patch.object(driver, "cli", fake),
            mock.patch.object(driver.time, "sleep"),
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

    def test_explicit_zero_sizes_reach_the_cli(self):
        args = driver.cluster_args(
            {"name": "dev", "workers": [{"count": 0, "cpus": 0, "memory": ""}]}
        )
        self.assertIn("count=0,cpus=0,memory=", args[args.index("--workers") + 1] + ",")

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

    def test_existing_flag_value_is_replaced(self):
        text = MANIFEST.replace(
            "    - --allow-privileged=true",
            "    - --service-node-port-range=30000-32000\n    - --allow-privileged=true",
        )
        out = driver.patch_apiserver_manifest(text, self.FLAGS, audit=False)
        self.assertEqual(out.count("service-node-port-range"), 1)
        self.assertIn("--service-node-port-range=1-32767", out)
        self.assertNotIn("30000-32000", out)

    def test_flag_the_spec_dropped_is_removed(self):
        with_flag = driver.patch_apiserver_manifest(MANIFEST, self.FLAGS, audit=False)
        out = driver.patch_apiserver_manifest(with_flag, [], audit=False)
        self.assertEqual(out, MANIFEST)

    def test_audit_off_removes_flags_mounts_and_volumes(self):
        flags = driver.apiserver_flags({"audit_policy": "/p"})
        on = driver.patch_apiserver_manifest(MANIFEST, flags, audit=True)
        off = driver.patch_apiserver_manifest(on, [], audit=False)
        self.assertEqual(off, MANIFEST)

    def test_missing_command_anchor_is_an_error(self):
        with self.assertRaises(driver.DriverError):
            driver.patch_apiserver_manifest("kind: Pod\n", self.FLAGS, audit=False)

    def test_missing_mount_anchors_are_an_error(self):
        broken = MANIFEST.replace("    volumeMounts:\n", "    volumeMountz:\n")
        with self.assertRaises(driver.DriverError):
            driver.patch_apiserver_manifest(broken, [], audit=True)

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
            [
                "audit-log-path",
                "audit-policy-file",
                "audit-log-maxage",
                "audit-log-maxbackup",
                "audit-log-maxsize",
                "service-node-port-range",
            ],
        )
        self.assertTrue(set(key for key, _ in flags) <= set(driver.MANAGED_FLAGS))


class NodeResolver(unittest.TestCase):
    CONF = "nameserver 192.168.64.1\ndomain cn.example.io\n"

    def test_upstream_skips_loopback(self):
        self.assertEqual(driver.first_upstream(self.CONF), "192.168.64.1")
        self.assertEqual(
            driver.first_upstream("nameserver 127.0.0.1\n" + self.CONF), "192.168.64.1"
        )
        self.assertEqual(driver.first_upstream("nameserver 127.0.0.53\n"), "")
        self.assertEqual(driver.first_upstream("nameserver ::1\n"), "")
        self.assertEqual(
            driver.first_upstream("nameserver ::1\nnameserver fe80::1%eth0\n"),
            "fe80::1%eth0",
        )

    def test_local_resolver_goes_first_once(self):
        once = driver.prefer_local_resolver(self.CONF)
        self.assertEqual(once.splitlines()[0], "nameserver 127.0.0.1")
        self.assertEqual(driver.prefer_local_resolver(once), once)
        self.assertIn("domain cn.example.io", once)

    def test_a_loopback_entry_in_a_later_position_moves_first(self):
        moved = driver.prefer_local_resolver(
            "nameserver 192.168.64.1\nnameserver 127.0.0.1\n"
        )
        self.assertEqual(
            moved.splitlines(), ["nameserver 127.0.0.1", "nameserver 192.168.64.1"]
        )


def out(stdout="", stderr="", code=0):
    return done(code, stdout, stderr)


class ClusterCli:
    """Stands in for `cli` in the cluster code: answers by command prefix, records every call."""

    def __init__(self, answers=None):
        self.calls = []
        self.answers = answers or {}

    def __call__(self, *args, check=True, quiet=False, env=None, stdin=None):
        self.calls.append(args)
        for prefix, result in self.answers.items():
            if args[: len(prefix)] == prefix:
                if check and result.returncode != 0:
                    raise SystemExit(result.returncode)
                return result
        return out()

    def ran(self, *prefix):
        return any(call[: len(prefix)] == prefix for call in self.calls)


def listing(*entries, code=0, raw=None):
    body = json.dumps(list(entries)) if raw is None else raw
    return out(body, "boom" if code else "", code)


RUNNING = {"id": "dev", "status": {"state": "running"}}
STOPPED = {"id": "dev", "status": {"state": "stopped"}}


class ClusterLookup(unittest.TestCase):
    def find(self, result):
        fake = ClusterCli({("cluster", "list"): result})
        with mock.patch.object(driver, "cli", fake):
            return driver.find_cluster("dev")

    def test_found_and_not_found(self):
        self.assertEqual(self.find(listing(RUNNING))["id"], "dev")
        self.assertIsNone(self.find(listing({"id": "other"})))
        self.assertIsNone(self.find(listing()))

    def test_a_failed_list_is_an_error_not_an_empty_list(self):
        with self.assertRaises(driver.DriverError):
            self.find(listing(code=1))

    def test_unreadable_output_is_an_error(self):
        with self.assertRaises(driver.DriverError):
            self.find(listing(raw="not json"))
        with self.assertRaises(driver.DriverError):
            self.find(listing(raw="{}"))

    def test_an_entry_without_an_id_is_an_error_not_an_absence(self):
        for raw in ("[null]", '[{"name": "dev"}]', '[{"id": 3}]'):
            with self.subTest(raw=raw), self.assertRaises(driver.DriverError):
                self.find(listing(raw=raw))


class EnsureCluster(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.spec = {"name": "dev", "kubeconfig": str(Path(self.tmp.name) / "kc.yaml")}

    def run_ensure(self, answers):
        fake = ClusterCli(answers)

        def call(*args, **kwargs):
            result = fake(*args, **kwargs)
            if args[:2] == ("cluster", "create") and result.returncode == 0:
                Path(self.spec["kubeconfig"]).write_text("current-context: dev\n")
            return result

        with mock.patch.object(driver, "cli", call):
            try:
                driver.ensure_cluster(self.spec)
            except (SystemExit, driver.DriverError) as err:
                return fake, err
        return fake, None

    def test_a_failed_list_never_creates_or_deletes(self):
        fake, err = self.run_ensure({("cluster", "list"): listing(code=1)})
        self.assertIsInstance(err, driver.DriverError)
        self.assertFalse(fake.ran("cluster", "create"))
        self.assertFalse(fake.ran("cluster", "delete"))

    def test_running_cluster_is_kept_and_its_config_written_privately(self):
        fake = ClusterCli({("cluster", "list"): listing(RUNNING)})

        def call(*args, **kwargs):
            if args[:2] == ("cluster", "write-config"):
                Path(self.spec["kubeconfig"]).write_text("current-context: dev\n")
            return fake(*args, **kwargs)

        with mock.patch.object(driver, "cli", call):
            driver.ensure_cluster(self.spec)
        self.assertTrue(fake.ran("cluster", "write-config"))
        self.assertEqual(
            stat.S_IMODE(Path(self.spec["kubeconfig"]).stat().st_mode), 0o600
        )
        self.assertFalse(fake.ran("cluster", "create"))

    def test_degraded_cluster_is_kept(self):
        degraded = {"id": "dev", "status": {"state": "degraded"}}
        # The fake CLI writes nothing: stand in for the file write-config would leave.
        Path(self.spec["kubeconfig"]).write_text("current-context: dev\n")
        with self.assertLogs(driver.LOG, "WARNING"):
            fake, err = self.run_ensure({("cluster", "list"): listing(degraded)})
        self.assertIsNone(err)
        self.assertTrue(fake.ran("cluster", "write-config"))
        self.assertFalse(fake.ran("cluster", "delete"))
        self.assertFalse(fake.ran("cluster", "create"))

    def test_an_unknown_state_is_an_error_not_a_replacement(self):
        fake, err = self.run_ensure({("cluster", "list"): listing({"id": "dev"})})
        self.assertIsInstance(err, driver.DriverError)
        self.assertFalse(fake.ran("cluster", "delete"))
        self.assertFalse(fake.ran("cluster", "create"))

    def test_an_old_kubeconfig_is_private_before_create_writes_it(self):
        config = Path(self.spec["kubeconfig"])
        config.write_text("old\n")
        config.chmod(0o644)
        fake = ClusterCli({("cluster", "list"): listing()})
        modes = []

        def call(*args, **kwargs):
            if args[:2] == ("cluster", "create"):
                modes.append(stat.S_IMODE(config.stat().st_mode))
            return fake(*args, **kwargs)

        with mock.patch.object(driver, "cli", call):
            driver.ensure_cluster(self.spec)
        self.assertEqual(modes, [0o600])

    def test_missing_cluster_is_created(self):
        fake, err = self.run_ensure({("cluster", "list"): listing()})
        self.assertIsNone(err)
        self.assertTrue(fake.ran("cluster", "create"))

    def test_stopped_cluster_is_replaced_after_a_warning(self):
        with self.assertLogs(driver.LOG, "WARNING"):
            fake, _ = self.run_ensure({("cluster", "list"): listing(STOPPED)})
        self.assertTrue(fake.ran("cluster", "delete"))
        self.assertTrue(fake.ran("cluster", "create"))

    def test_failed_delete_of_a_stopped_cluster_stops_before_create(self):
        fake, err = self.run_ensure(
            {
                ("cluster", "list"): listing(STOPPED),
                ("cluster", "delete"): out("", "busy", 1),
            }
        )
        self.assertIsInstance(err, SystemExit)
        self.assertFalse(fake.ran("cluster", "create"))

    def test_failed_create_cleans_up_only_what_this_run_made(self):
        fake, err = self.run_ensure(
            {
                ("cluster", "list"): listing(),
                ("cluster", "create"): out("", "no space", 3),
            }
        )
        self.assertIsInstance(err, SystemExit)
        # The cleanup looks the cluster up again; the fake still reports none, so nothing is deleted.
        self.assertFalse(fake.ran("cluster", "delete"))

    def test_failed_create_deletes_the_partial_cluster(self):
        lists = iter([listing(), listing(RUNNING)])

        fake = ClusterCli({("cluster", "create"): out("", "late failure", 3)})
        original = fake.__call__

        def call(*args, **kwargs):
            if args[:2] == ("cluster", "list"):
                fake.calls.append(args)
                return next(lists)
            return original(*args, **kwargs)

        with mock.patch.object(driver, "cli", call):
            with self.assertRaises(SystemExit):
                driver.ensure_cluster(self.spec)
        self.assertTrue(fake.ran("cluster", "delete"))

    def test_keep_env_skips_the_cleanup(self):
        with mock.patch.dict(os.environ, {"CONTAINER_DRIVER_KEEP": "1"}):
            fake, _ = self.run_ensure(
                {
                    ("cluster", "list"): listing(),
                    ("cluster", "create"): out("", "x", 3),
                }
            )
        self.assertFalse(fake.ran("cluster", "delete"))


class ClusterHygiene(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.config = Path(self.tmp.name) / "kc.yaml"
        self.spec = {"name": "dev", "kubeconfig": str(self.config)}

    def test_a_failed_create_keeps_a_kubeconfig_that_was_already_there(self):
        self.config.write_text("current-context: other\n")
        lists = iter([listing(), listing(RUNNING)])
        fake = ClusterCli({("cluster", "create"): out("", "late failure", 3)})
        original = fake.__call__

        def call(*args, **kwargs):
            if args[:2] == ("cluster", "list"):
                fake.calls.append(args)
                return next(lists)
            return original(*args, **kwargs)

        with mock.patch.object(driver, "cli", call):
            with self.assertRaises(SystemExit):
                driver.ensure_cluster(self.spec)
        self.assertTrue(fake.ran("cluster", "delete"))
        self.assertTrue(self.config.exists())

    def test_a_running_cluster_replaces_a_stale_kubeconfig(self):
        self.config.write_text("current-context: other\n")
        fake = ClusterCli({("cluster", "list"): listing(RUNNING)})

        def call(*args, **kwargs):
            if args[:2] == ("cluster", "write-config"):
                self.config.write_text("current-context: dev\n")
            return fake(*args, **kwargs)

        with mock.patch.object(driver, "cli", call):
            driver.ensure_cluster(self.spec)
        self.assertEqual(driver.current_context(str(self.config)), "dev")

    def test_a_running_cluster_gets_a_current_context(self):
        written = "apiVersion: v1\nkind: Config\n"
        for before in ("", "current-context: other\n"):
            with self.subTest(before=before):
                fake = ClusterCli({("cluster", "list"): listing(RUNNING)})

                def call(*args, **kwargs):
                    if args[:2] == ("cluster", "write-config"):
                        self.config.write_text(written + before)
                    return fake(*args, **kwargs)

                with mock.patch.object(driver, "cli", call):
                    driver.ensure_cluster(self.spec)
                self.assertEqual(
                    self.config.read_text(), written + "current-context: dev\n"
                )

    def test_an_unwritable_context_is_an_error(self):
        with self.assertRaises(driver.DriverError):
            driver.set_current_context(str(self.config), "dev")

    def test_a_running_cluster_tightens_a_loose_kubeconfig(self):
        self.config.write_text("current-context: dev\n")
        self.config.chmod(0o644)
        fake = ClusterCli({("cluster", "list"): listing(RUNNING)})
        with mock.patch.object(driver, "cli", fake):
            driver.ensure_cluster(self.spec)
        self.assertEqual(stat.S_IMODE(self.config.stat().st_mode), 0o600)

    def test_unexpected_network_json_is_a_driver_error(self):
        for body in ("{}", "[null]"):
            fake = ClusterCli(
                {
                    ("cluster", "list"): listing(ClusterInfo.ENTRY),
                    ("network", "ls"): out(body),
                }
            )
            with self.subTest(body=body), mock.patch.object(driver, "cli", fake):
                if body == "{}":
                    with self.assertRaises(driver.DriverError):
                        driver.cluster_info("dev")
                else:
                    self.assertEqual(driver.cluster_info("dev")["gateway"], "")


class DestroyCluster(unittest.TestCase):
    def test_deletes_the_cluster_and_its_kubeconfig(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "kc.yaml"
            config.write_text("x")
            fake = ClusterCli({("cluster", "list"): listing(RUNNING)})
            with mock.patch.object(driver, "cli", fake):
                driver.destroy_cluster({"name": "dev", "kubeconfig": str(config)})
            self.assertTrue(fake.ran("cluster", "delete"))
            self.assertFalse(config.exists())

    def test_a_cluster_that_is_gone_is_fine(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = ClusterCli({("cluster", "list"): listing()})
            with mock.patch.object(driver, "cli", fake):
                driver.destroy_cluster(
                    {"name": "dev", "kubeconfig": str(Path(tmp) / "kc.yaml")}
                )
            self.assertFalse(fake.ran("cluster", "delete"))

    def test_an_unreadable_list_deletes_nothing(self):
        fake = ClusterCli({("cluster", "list"): listing(code=1)})
        with mock.patch.object(driver, "cli", fake):
            with self.assertRaises(driver.DriverError):
                driver.destroy_cluster({"name": "dev", "kubeconfig": "/nonexistent/kc"})
        self.assertFalse(fake.ran("cluster", "delete"))


class ClusterInfo(unittest.TestCase):
    ENTRY = {
        "id": "dev",
        "configuration": {"fqdn": "dev.example.test"},
        "status": {"state": "running", "nodes": [{"addresses": ["192.168.64.5/24"]}]},
    }
    NETWORKS = [
        {"status": {"ipv4Subnet": "10.0.0.0/24", "ipv4Gateway": "10.0.0.1"}},
        {"status": {"ipv4Subnet": "192.168.64.0/24", "ipv4Gateway": "192.168.64.1"}},
    ]

    def info(self, entry=None, networks=None, kubeconfig=""):
        fake = ClusterCli(
            {
                ("cluster", "list"): listing(*([entry] if entry else [])),
                ("network", "ls"): out(json.dumps(networks or self.NETWORKS)),
            }
        )
        with mock.patch.object(driver, "cli", fake):
            return driver.cluster_info("dev", kubeconfig)

    def test_endpoint_and_gateway_with_a_cidr_address(self):
        result = self.info(self.ENTRY)
        self.assertEqual(result["endpoint"], "https://dev.example.test:6443")
        self.assertEqual(result["gateway"], "192.168.64.1")

    def test_missing_cluster_is_an_error(self):
        with self.assertRaises(driver.DriverError):
            self.info(None)

    def test_context_comes_from_the_kubeconfig(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "kc.yaml"
            config.write_text("apiVersion: v1\ncurrent-context: apple-dev\n")
            self.assertEqual(
                self.info(self.ENTRY, kubeconfig=str(config))["context"], "apple-dev"
            )

    def test_a_kubeconfig_without_a_context_is_an_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "kc.yaml"
            config.write_text("apiVersion: v1\n")
            with self.assertRaises(driver.DriverError):
                self.info(self.ENTRY, kubeconfig=str(config))

    def test_a_failed_network_listing_is_an_error(self):
        fake = ClusterCli(
            {
                ("cluster", "list"): listing(self.ENTRY),
                ("network", "ls"): out("", "down", 1),
            }
        )
        with mock.patch.object(driver, "cli", fake):
            with self.assertRaises(driver.DriverError):
                driver.cluster_info("dev")


class NodeSettings(unittest.TestCase):
    def test_a_setting_that_cannot_be_applied_is_an_error(self):
        spec = {"name": "dev", "service_node_port_range": "1-32767"}
        with (
            mock.patch.object(driver, "node_exec", return_value=out("", "no", 1)),
            self.assertRaises(driver.DriverError),
        ):
            driver.ensure_node(spec)

    def test_labels_without_kubectl_are_an_error(self):
        spec = {"name": "dev", "labels": {"a": "b"}}
        with (
            mock.patch.object(driver, "node_exec", return_value=out()),
            mock.patch.object(driver, "patch_node_apiserver"),
            mock.patch.object(driver.shutil, "which", return_value=None),
        ):
            with self.assertRaises(driver.DriverError):
                driver.ensure_node(spec)

    def test_an_unreachable_node_is_an_error_even_with_nothing_wanted(self):
        with (
            mock.patch.object(driver, "node_exec", return_value=out("", "no", 1)),
            self.assertRaises(driver.DriverError),
        ):
            driver.ensure_node({"name": "dev"})

    def test_flags_are_live_only_when_they_match_exactly(self):
        flags = [("service-node-port-range", "1-32767")]
        command = ["kube-apiserver", "--service-node-port-range=1-32767", "--x=y"]
        self.assertTrue(driver.flags_are_live(command, flags))
        self.assertFalse(driver.flags_are_live(["kube-apiserver"], flags))
        self.assertFalse(
            driver.flags_are_live(["--service-node-port-range=30000-32000"], flags)
        )
        self.assertFalse(driver.flags_are_live(command, []))

    def test_wait_only_returns_once_the_flags_are_live(self):
        flags = [("service-node-port-range", "1-32767")]
        commands = iter([["kube-apiserver"], ["--service-node-port-range=1-32767"]])
        with (
            mock.patch.object(driver, "api_ready", return_value=True),
            mock.patch.object(
                driver,
                "live_apiserver_command",
                side_effect=lambda spec: next(commands),
            ),
            mock.patch.object(driver.time, "sleep"),
        ):
            driver.wait_api_restart({"name": "dev"}, flags, timeout=60)

    def test_wait_gives_up_with_an_error(self):
        with (
            mock.patch.object(driver, "api_ready", return_value=False),
            mock.patch.object(driver.time, "sleep"),
            mock.patch.object(driver.time, "monotonic", side_effect=[0, 0, 500]),
        ):
            with self.assertRaises(driver.DriverError):
                driver.wait_api_restart({"name": "dev"}, [], timeout=10)

    def test_the_live_command_is_read_from_the_pod_json(self):
        pod = {"spec": {"containers": [{"command": ["kube-apiserver", "--x=y"]}]}}
        with mock.patch.object(driver, "kubectl", return_value=out(json.dumps(pod))):
            self.assertEqual(
                driver.live_apiserver_command({"name": "dev"}),
                ["kube-apiserver", "--x=y"],
            )
        with mock.patch.object(driver, "kubectl", return_value=out("not json")):
            self.assertIsNone(driver.live_apiserver_command({"name": "dev"}))

    def test_a_changed_audit_policy_restarts_the_api_server(self):
        with tempfile.TemporaryDirectory() as tmp:
            policy = Path(tmp) / "policy.yaml"
            policy.write_text("new")
            spec = {"name": "dev", "audit_policy": str(policy)}
            calls = []

            def node_exec(spec, *command, stdin=None, check=True):
                calls.append(command)
                if command[:2] == ("cat", driver.AUDIT_POLICY_PATH):
                    return out("old")
                if command[:2] == ("cat", driver.APISERVER_MANIFEST):
                    return out("manifest")
                return out()

            with (
                mock.patch.object(driver, "node_exec", node_exec),
                mock.patch.object(driver, "apiserver_flags", return_value=[]),
                mock.patch.object(
                    driver, "patch_apiserver_manifest", return_value="manifest"
                ),
                mock.patch.object(driver, "wait_api_restart") as wait,
            ):
                driver.patch_node_apiserver(spec)
        self.assertTrue(any("sleep" in " ".join(c) for c in calls))
        wait.assert_called_once()

    def test_an_unchanged_policy_and_manifest_only_verifies(self):
        with tempfile.TemporaryDirectory() as tmp:
            policy = Path(tmp) / "policy.yaml"
            policy.write_text("same")
            spec = {"name": "dev", "audit_policy": str(policy)}
            calls = []

            def node_exec(spec, *command, stdin=None, check=True):
                calls.append(command)
                if command[:2] == ("cat", driver.AUDIT_POLICY_PATH):
                    return out("same")
                if command[:2] == ("cat", driver.APISERVER_MANIFEST):
                    return out("manifest")
                return out()

            with (
                mock.patch.object(driver, "node_exec", node_exec),
                mock.patch.object(driver, "apiserver_flags", return_value=[]),
                mock.patch.object(
                    driver, "patch_apiserver_manifest", return_value="manifest"
                ),
                mock.patch.object(driver, "wait_api_restart") as wait,
            ):
                driver.patch_node_apiserver(spec)
        self.assertFalse(any("sleep" in " ".join(c) for c in calls))
        wait.assert_called_once()

    def test_a_node_nobody_configured_is_not_verified(self):
        def node_exec(spec, *command, stdin=None, check=True):
            return out("manifest")

        with (
            mock.patch.object(driver, "node_exec", node_exec),
            mock.patch.object(driver, "apiserver_flags", return_value=[]),
            mock.patch.object(
                driver, "patch_apiserver_manifest", return_value="manifest"
            ),
            mock.patch.object(driver, "wait_api_restart") as wait,
        ):
            driver.patch_node_apiserver({"name": "dev"})
        wait.assert_not_called()

    def test_dnsmasq_without_an_upstream_is_an_error_before_resolv_conf_changes(self):
        calls = []

        def node_exec(spec, *command, stdin=None, check=True):
            calls.append(command)
            if command[:2] == ("cat", "/etc/resolv.conf"):
                return out("nameserver 127.0.0.53\n")
            return out()

        with (
            mock.patch.object(driver, "node_exec", node_exec),
            self.assertRaises(driver.DriverError),
        ):
            driver.patch_node_dnsmasq(
                {"name": "dev", "dnsmasq": {"domain": "x.test", "script": "s.sh"}}
            )
        self.assertFalse(any("cat > /etc/resolv.conf" in " ".join(c) for c in calls))

    def test_a_failed_dnsmasq_script_restores_resolv_conf(self):
        written = []

        def node_exec(spec, *command, stdin=None, check=True):
            if command[:2] == ("cat", "/etc/resolv.conf"):
                return out(NodeResolver.CONF)
            if command[-1] == "cat > /etc/resolv.conf":
                written.append(stdin)
            if command[0] == "env":
                raise SystemExit(1)
            return out()

        with tempfile.NamedTemporaryFile("w") as script:
            spec = {"name": "dev", "dnsmasq": {"domain": "x", "script": script.name}}
            with (
                mock.patch.object(driver, "node_exec", node_exec),
                self.assertRaises(SystemExit),
            ):
                driver.patch_node_dnsmasq(spec)
        conf = NodeResolver.CONF
        self.assertEqual(written, [driver.prefer_local_resolver(conf), conf])

    def test_a_label_dropped_from_the_spec_is_removed_from_the_node(self):
        node = {"metadata": {"annotations": {driver.LABELS_ANNOTATION: "old,keep"}}}
        seen = []

        def kubectl(spec, *args):
            seen.append(args)
            return out(json.dumps(node)) if args[0] == "get" else out()

        with (
            mock.patch.object(driver, "kubectl", kubectl),
            mock.patch.object(driver, "api_ready", return_value=True),
        ):
            driver.label_node({"name": "dev", "labels": {"keep": "1"}})
        self.assertIn(("label", "node", "dev", "old-"), seen)
        self.assertIn(("label", "node", "dev", "keep=1", "--overwrite"), seen)
        self.assertTrue(any(a[0] == "annotate" and "keep" in a[3] for a in seen))

    def test_a_failed_annotation_is_an_error(self):
        def kubectl(spec, *args):
            if args[0] == "get":
                return out(json.dumps({"metadata": {}}))
            if args[0] == "annotate":
                return out("", "denied", 1)
            return out()

        with (
            mock.patch.object(driver, "kubectl", kubectl),
            mock.patch.object(driver, "api_ready", return_value=True),
            self.assertRaises(SystemExit),
        ):
            driver.label_node({"name": "dev", "labels": {"keep": "1"}})

    def test_main_turns_a_driver_error_into_a_failure_status(self):
        with (
            mock.patch.object(
                driver, "cli", ClusterCli({("cluster", "list"): listing(code=1)})
            ),
            mock.patch.object(driver.sys, "stdin", io.StringIO('{"name": "dev"}')),
            mock.patch.dict(os.environ, {"CONTAINER_DRIVER_LOG": os.devnull}),
        ):
            self.assertEqual(driver.main(["info", "cluster"]), 1)


if __name__ == "__main__":
    unittest.main()
