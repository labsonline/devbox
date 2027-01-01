#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Unit tests for redfish.py. Run: uv run python -m unittest discover -s machine/redfish/files"""

import json
import os
import socket
import stat
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import Any
from unittest import mock

import redfish

SYSTEM = "/redfish/v1/Systems/1"
ISO_SLOT = "/redfish/v1/Managers/1/VirtualMedia/CD"
SEED_SLOT = "/redfish/v1/Managers/1/VirtualMedia/Floppy"


class FakeClient:
    """Stands in for redfish.Client: a dict of resources and a log of writes."""

    def __init__(self, power: str = "Off") -> None:
        self.timeout = 30
        self.power = power
        self.writes: list[tuple[str, str, dict[str, Any] | None]] = []
        self.fail_inserts = 0
        self.insert_error: type[redfish.RedfishError] = redfish.RedfishError
        self.fail_ejects = 0
        self.resources: dict[str, dict[str, Any]] = {
            "/redfish/v1/Systems": {"Members": [{"@odata.id": SYSTEM}]},
            "/redfish/v1/Managers": {
                "Members": [{"@odata.id": "/redfish/v1/Managers/1"}]
            },
            "/redfish/v1/Managers/1": {
                "VirtualMedia": {"@odata.id": "/redfish/v1/Managers/1/VirtualMedia"}
            },
            "/redfish/v1/Managers/1/VirtualMedia": {
                "Members": [{"@odata.id": ISO_SLOT}, {"@odata.id": SEED_SLOT}]
            },
            ISO_SLOT: {
                "Id": "CD",
                "MediaTypes": ["CD", "DVD"],
                "Actions": {
                    redfish.INSERT: {"target": ISO_SLOT + "/Insert"},
                    redfish.EJECT: {"target": ISO_SLOT + "/Eject"},
                },
            },
            SEED_SLOT: {
                "Id": "Floppy",
                "MediaTypes": ["Floppy", "USBStick"],
                "Inserted": False,
                "Actions": {
                    redfish.INSERT: {"target": SEED_SLOT + "/Insert"},
                    redfish.EJECT: {"target": SEED_SLOT + "/Eject"},
                },
            },
        }

    def system(self) -> dict[str, Any]:
        return {
            "Id": "1",
            "Name": "node",
            "PowerState": self.power,
            "Actions": {
                redfish.RESET: {
                    "target": SYSTEM + "/Reset",
                    "ResetType@Redfish.AllowableValues": [
                        "On",
                        "ForceOff",
                        "ForceRestart",
                    ],
                }
            },
            "VirtualMedia": {"@odata.id": "/redfish/v1/Managers/1/VirtualMedia"},
        }

    def members(self, path: str) -> list[str]:
        return [m["@odata.id"] for m in self.resources[path]["Members"]]

    def call(
        self,
        method: str,
        path: str,
        body: dict[str, Any] | None = None,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        if method == "GET":
            return self.system() if path == SYSTEM else self.resources[path]
        self.writes.append((method, path, body))
        if path.endswith("/Insert") and self.fail_inserts > 0:
            self.fail_inserts -= 1
            raise self.insert_error("rejected")
        if path.endswith("/Eject") and self.fail_ejects > 0:
            self.fail_ejects -= 1
            raise redfish.RedfishError("rejected")
        if path.endswith(("/Insert", "/Eject")):
            self.resources[path.rsplit("/", 1)[0]]["Inserted"] = path.endswith(
                "/Insert"
            )
        if path.endswith("/Reset") and body:
            self.power = "Off" if body["ResetType"] == "ForceOff" else "On"
        return {}


class PickTests(unittest.TestCase):
    def slots(self) -> list[tuple[str, dict[str, Any]]]:
        return [
            ("/a", {"Id": "A", "MediaTypes": ["DVD"]}),
            ("/b", {"Id": "B", "MediaTypes": ["CD"]}),
            ("/f", {"Id": "F", "MediaTypes": ["Floppy"]}),
        ]

    def test_pick_slot_by_id(self) -> None:
        self.assertEqual(
            redfish.pick_slot(self.slots(), "B", redfish.CD_TYPES)[0], "/b"
        )

    def test_pick_slot_prefers_earlier_type(self) -> None:
        self.assertEqual(redfish.pick_slot(self.slots(), "", redfish.CD_TYPES)[0], "/b")

    def test_pick_slot_falls_back_to_second_type(self) -> None:
        only_dvd = [self.slots()[0]]
        self.assertEqual(redfish.pick_slot(only_dvd, "", redfish.CD_TYPES)[0], "/a")

    def test_pick_slot_excludes(self) -> None:
        picked = redfish.pick_slot(
            self.slots(), "", redfish.CD_TYPES, frozenset({"/b"})
        )
        self.assertEqual(picked[0], "/a")

    def test_pick_slot_none_free(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            redfish.pick_slot(self.slots(), "", redfish.FLOPPY_TYPES, frozenset({"/f"}))

    def test_pick_slot_prefers_an_empty_slot_over_a_populated_one(self) -> None:
        slots = [
            ("/f1", {"Id": "F1", "MediaTypes": ["Floppy"], "Inserted": True}),
            ("/f2", {"Id": "F2", "MediaTypes": ["USBStick"], "Inserted": False}),
        ]
        self.assertEqual(redfish.pick_slot(slots, "", redfish.FLOPPY_TYPES)[0], "/f2")

    def test_pick_slot_treats_an_unknown_state_as_occupied(self) -> None:
        slots = [
            ("/f1", {"Id": "F1", "MediaTypes": ["Floppy"]}),
            ("/f2", {"Id": "F2", "MediaTypes": ["Floppy"], "Inserted": False}),
        ]
        self.assertEqual(redfish.pick_slot(slots, "", redfish.FLOPPY_TYPES)[0], "/f2")

    def test_pick_slot_reuses_a_populated_slot_when_none_is_empty(self) -> None:
        slots = [("/f1", {"Id": "F1", "MediaTypes": ["Floppy"], "Inserted": True})]
        self.assertEqual(redfish.pick_slot(slots, "", redfish.FLOPPY_TYPES)[0], "/f1")

    def test_pick_slot_rejects_a_named_slot_of_the_wrong_type(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            redfish.pick_slot(self.slots(), "B", redfish.FLOPPY_TYPES)

    def test_pick_system_single_and_by_name(self) -> None:
        client = FakeClient()
        self.assertEqual(redfish.pick_system(client, "")[0], SYSTEM)  # type: ignore[arg-type]
        self.assertEqual(redfish.pick_system(client, "node")[0], SYSTEM)  # type: ignore[arg-type]

    def test_pick_system_unknown(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            redfish.pick_system(FakeClient(), "other")  # type: ignore[arg-type]

    def test_same_host_ignores_case_and_domain(self) -> None:
        self.assertTrue(redfish.same_host("Node-01.lab.example.com", "node-01"))
        self.assertFalse(redfish.same_host("node-02", "node-01"))


class MountTests(unittest.TestCase):
    def test_retries_with_image_only(self) -> None:
        client = FakeClient()
        client.fail_inserts = 1
        redfish.mount(client, ISO_SLOT, client.resources[ISO_SLOT], "http://x/i.iso")  # type: ignore[arg-type]
        posts = [w for w in client.writes if w[1].endswith("/Insert")]
        self.assertEqual(len(posts), 2)
        self.assertEqual(posts[1][2], {"Image": "http://x/i.iso"})

    def test_a_timed_out_insert_is_not_repeated(self) -> None:
        client = FakeClient()
        client.fail_inserts = 1
        client.insert_error = redfish.RedfishTimeout
        with self.assertRaises(redfish.RedfishTimeout):
            redfish.mount(client, ISO_SLOT, client.resources[ISO_SLOT], "http://x/i.iso")  # type: ignore[arg-type]
        posts = [w for w in client.writes if w[1].endswith("/Insert")]
        self.assertEqual(len(posts), 1)

    def test_a_dropped_insert_is_not_repeated(self) -> None:
        client = FakeClient()
        client.fail_inserts = 1
        client.insert_error = redfish.RedfishTransient
        with self.assertRaises(redfish.RedfishTransient):
            redfish.mount(client, ISO_SLOT, client.resources[ISO_SLOT], "http://x/i.iso")  # type: ignore[arg-type]
        posts = [w for w in client.writes if w[1].endswith("/Insert")]
        self.assertEqual(len(posts), 1)

    def test_an_accepted_insert_is_awaited(self) -> None:
        client = FakeClient()
        states = iter([False, False, True])
        client.call = lambda method, path, *_, **__: (  # type: ignore[method-assign]
            {"Inserted": next(states)} if method == "GET" else {}
        )
        with mock.patch.object(redfish, "POLL_INTERVAL", 0.01):
            redfish.mount(client, ISO_SLOT, client.resources[ISO_SLOT], "http://x/i.iso")  # type: ignore[arg-type]
        self.assertIsNone(next(states, None))

    def test_fails_when_both_payloads_fail(self) -> None:
        client = FakeClient()
        client.fail_inserts = 2
        with self.assertRaises(redfish.RedfishError):
            redfish.mount(client, ISO_SLOT, client.resources[ISO_SLOT], "http://x/i.iso")  # type: ignore[arg-type]


class PatchOnlyBmc:
    """A slot without actions that rejects Inserted, as on iLO 4."""

    def __init__(self, inserted: bool) -> None:
        self.inserted = inserted
        self.writes: list[dict[str, Any] | None] = []
        self.error: type[redfish.RedfishError] = redfish.RedfishError

    def call(
        self,
        method: str,
        path: str,
        body: dict[str, Any] | None = None,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        if method == "GET":
            return {"Inserted": self.inserted}
        self.writes.append(body)
        if body is None or "Inserted" in body:
            raise self.error("PropertyUnknown: Inserted")
        self.inserted = body["Image"] is not None
        return {}


class PatchMediaTests(unittest.TestCase):
    URL = "http://x/i.iso"

    def test_mount_retries_with_image_only(self) -> None:
        bmc = PatchOnlyBmc(inserted=False)
        redfish.mount(bmc, ISO_SLOT, {"Inserted": False}, self.URL)  # type: ignore[arg-type]
        self.assertEqual(
            bmc.writes,
            [{"Image": self.URL, "Inserted": True}, {"Image": self.URL}],
        )
        self.assertTrue(bmc.inserted)

    def test_eject_falls_back_to_a_null_image(self) -> None:
        bmc = PatchOnlyBmc(inserted=True)
        redfish.eject(bmc, ISO_SLOT, {"Inserted": True})  # type: ignore[arg-type]
        self.assertEqual(bmc.writes, [{"Inserted": False}, {"Image": None}])
        self.assertFalse(bmc.inserted)

    def test_a_timed_out_patch_is_not_repeated(self) -> None:
        bmc = PatchOnlyBmc(inserted=False)
        bmc.error = redfish.RedfishTimeout
        with self.assertRaises(redfish.RedfishTimeout):
            redfish.mount(bmc, ISO_SLOT, {"Inserted": False}, self.URL)  # type: ignore[arg-type]
        self.assertEqual(len(bmc.writes), 1)


class RestartTests(unittest.TestCase):
    def resets(self, client: FakeClient) -> list[str]:
        return [w[2]["ResetType"] for w in client.writes if w[2]]  # type: ignore[index]

    def test_off_host_gets_on(self) -> None:
        client = FakeClient("Off")
        redfish.restart(client, SYSTEM, client.system(), "ForceRestart", 5)  # type: ignore[arg-type]
        self.assertEqual(self.resets(client), ["On"])

    def test_allowed_type_is_used(self) -> None:
        client = FakeClient("On")
        redfish.restart(client, SYSTEM, client.system(), "ForceRestart", 5)  # type: ignore[arg-type]
        self.assertEqual(self.resets(client), ["ForceRestart"])

    def test_power_cycle_is_emulated(self) -> None:
        client = FakeClient("On")
        with mock.patch.object(redfish, "POLL_INTERVAL", 0.01):
            redfish.restart(client, SYSTEM, client.system(), "PowerCycle", 5)  # type: ignore[arg-type]
        self.assertEqual(self.resets(client), ["ForceOff", "On"])

    def test_falls_back_to_an_allowed_type(self) -> None:
        client = FakeClient("On")
        system = client.system()
        system["Actions"][redfish.RESET]["ResetType@Redfish.AllowableValues"] = [
            "GracefulRestart"
        ]
        redfish.restart(client, SYSTEM, system, "ForceRestart", 5)  # type: ignore[arg-type]
        self.assertEqual(self.resets(client), ["GracefulRestart"])

    def test_a_dropped_on_is_verified(self) -> None:
        client = FakeClient("Off")
        with mock.patch.object(
            client, "call", side_effect=redfish.RedfishTransient("dropped")
        ):
            redfish.restart(client, SYSTEM, client.system(), "ForceRestart", 5)  # type: ignore[arg-type]

    def test_no_usable_type(self) -> None:
        client = FakeClient("On")
        system = client.system()
        system["Actions"][redfish.RESET]["ResetType@Redfish.AllowableValues"] = ["Nmi"]
        with self.assertRaises(redfish.RedfishError):
            redfish.restart(client, SYSTEM, system, "ForceRestart", 5)  # type: ignore[arg-type]


class WaitUntilTests(unittest.TestCase):
    def test_transient_errors_do_not_fail_the_wait(self) -> None:
        answers = iter([redfish.RedfishTransient("503"), False, True])

        def check() -> bool:
            value = next(answers)
            if isinstance(value, Exception):
                raise value
            return value

        with mock.patch.object(redfish, "POLL_INTERVAL", 0.01):
            redfish.wait_until(check, "thing", 5)

    def test_a_refused_request_fails_at_once(self) -> None:
        check = mock.Mock(side_effect=redfish.RedfishError("HTTP 401"))
        with self.assertRaises(redfish.RedfishError):
            redfish.wait_until(check, "thing", 5)
        check.assert_called_once()

    def test_times_out(self) -> None:
        with mock.patch.object(redfish, "POLL_INTERVAL", 0.01):
            with self.assertRaises(redfish.RedfishError):
                redfish.wait_until(lambda: False, "thing", 0.05)


class Bmc(BaseHTTPRequestHandler):
    """A BMC double: /flaky answers 503 twice then 200, /elsewhere redirects off-origin."""

    hits: dict[str, int] = {}

    def reply(
        self, code: int, body: dict[str, Any] | None = None, location: str = ""
    ) -> None:
        self.send_response(code)
        if location:
            self.send_header("Location", location)
        payload = json.dumps(body or {}).encode()
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self) -> None:
        Bmc.hits[self.path] = Bmc.hits.get(self.path, 0) + 1
        if self.path == "/flaky":
            self.reply(503 if Bmc.hits[self.path] < 3 else 200, {"ok": True})
        elif self.path == "/elsewhere":
            self.reply(302, location="http://192.0.2.1/steal")
        elif self.path == "/moved":
            self.reply(301, location="/flaky")
        else:
            self.reply(404)

    def do_POST(self) -> None:
        Bmc.hits[self.path] = Bmc.hits.get(self.path, 0) + 1
        self.reply(503)

    def log_message(self, *_: Any) -> None:
        pass


class ClientTests(unittest.TestCase):
    def setUp(self) -> None:
        Bmc.hits = {}
        self.server = HTTPServer(("127.0.0.1", 0), Bmc)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.client = redfish.Client(
            f"http://127.0.0.1:{self.server.server_port}", "u", "p", False, timeout=5
        )
        patcher = mock.patch.object(redfish, "RETRY_DELAY", 0.0)
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def test_get_retries_a_5xx(self) -> None:
        self.assertEqual(self.client.call("GET", "/flaky"), {"ok": True})
        self.assertEqual(Bmc.hits["/flaky"], 3)

    def test_post_is_not_retried(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            self.client.call("POST", "/act", {})
        self.assertEqual(Bmc.hits["/act"], 1)

    def test_client_error_is_not_retried(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            self.client.call("GET", "/missing")
        self.assertEqual(Bmc.hits["/missing"], 1)

    def test_off_origin_redirect_is_refused(self) -> None:
        with self.assertRaises(redfish.RedfishError):
            self.client.call("GET", "/elsewhere")

    def test_same_origin_redirect_is_followed(self) -> None:
        self.assertEqual(self.client.call("GET", "/moved"), {"ok": True})


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def post(url: str, fields: str) -> None:
    request = urllib.request.Request(url, data=fields.encode(), method="POST")
    try:
        urllib.request.urlopen(
            request, timeout=5
        ).close()  # nosec B310 - loopback test listener
    except urllib.error.HTTPError:
        pass


class PhoneHomeTests(unittest.TestCase):
    def listen(self, hostname: str, timeout: float, send: Any) -> Exception | None:
        port = free_port()
        url = f"http://127.0.0.1:{port}/token-0123456789abcdef"
        thread = threading.Timer(0.3, send, args=(url,))
        thread.start()
        try:
            redfish.wait_phone_home(url, hostname, timeout)
        except redfish.RedfishError as err:
            return err
        finally:
            thread.cancel()
            thread.join()
        return None

    def test_matching_host_ends_the_wait_case_insensitively(self) -> None:
        err = self.listen("node-01", 10, lambda url: post(url, "hostname=NODE-01.lab"))
        self.assertIsNone(err)

    def test_other_host_is_ignored(self) -> None:
        err = self.listen("node-01", 1.5, lambda url: post(url, "hostname=intruder"))
        self.assertIsInstance(err, redfish.SignalTimeout)

    def test_wrong_path_is_ignored(self) -> None:
        err = self.listen(
            "node-01",
            1.5,
            lambda url: post(url.rsplit("/", 1)[0] + "/guess", "hostname=node-01"),
        )
        self.assertIsInstance(err, redfish.SignalTimeout)

    def test_silent_client_cannot_outlast_the_deadline(self) -> None:
        def stall(url: str) -> None:
            host, port = url.split("//")[1].split("/")[0].split(":")
            with socket.create_connection((host, int(port))) as sock:
                sock.sendall(b"POST /x HTTP/1.1\r\nContent-Length: 50\r\n\r\n")
                threading.Event().wait(3)

        with mock.patch.object(redfish, "HANDLER_TIMEOUT", 0.5):
            err = self.listen("node-01", 1.0, stall)
        self.assertIsInstance(err, redfish.SignalTimeout)


class MarkerBase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        patcher = mock.patch.object(tempfile, "tempdir", self.tmp.name)
        patcher.start()
        self.addCleanup(patcher.stop)
        env = mock.patch.dict(
            os.environ,
            {
                "REDFISH_URL": "https://bmc",
                "REDFISH_SYSTEM": "1",
                "MEDIA_URL": "http://x/i.iso",
                "REDFISH_USERNAME": "u",
                "REDFISH_PASSWORD": "p",  # nosec B105 - test value
                "REDFISH_TIMEOUT": "0.05",
                "REDFISH_WAIT_HOST": "127.0.0.1",
            },
        )
        env.start()
        self.addCleanup(env.stop)
        poll = mock.patch.object(redfish, "POLL_INTERVAL", 0.01)
        poll.start()
        self.addCleanup(poll.stop)


class MarkerTests(MarkerBase):
    def test_marker_dir_is_private(self) -> None:
        mode = stat.S_IMODE(redfish.marker_dir().stat().st_mode)
        self.assertEqual(mode, 0o700)

    def test_marker_dir_rejects_a_symlink(self) -> None:
        target = tempfile.mkdtemp()
        link = os.path.join(self.tmp.name, f"redfish-{os.getuid()}")
        os.symlink(target, link)
        with self.assertRaises(redfish.RedfishError):
            redfish.marker_dir()

    def test_wait_fails_when_this_run_mounted_media(self) -> None:
        redfish.mounted_marker().touch()
        with mock.patch.object(
            redfish.socket, "create_connection", side_effect=OSError
        ):
            self.assertEqual(redfish.cmd_wait(), 1)
        self.assertFalse(redfish.signal_marker().exists())

    def test_wait_only_warns_when_nothing_was_mounted(self) -> None:
        with mock.patch.object(
            redfish.socket, "create_connection", side_effect=OSError
        ):
            self.assertEqual(redfish.cmd_wait(), 0)

    def test_wait_records_the_signal(self) -> None:
        redfish.mounted_marker().touch()
        with mock.patch.object(redfish.socket, "create_connection"):
            self.assertEqual(redfish.cmd_wait(), 0)
        self.assertTrue(redfish.signal_marker().exists())


class EjectTests(MarkerBase):
    def run_eject(self, client: FakeClient) -> int:
        env = {"REDFISH_EJECT": "true", "SEED_URL": "http://x/seed.img"}
        with (
            mock.patch.dict(os.environ, env),
            mock.patch.object(redfish, "connect", return_value=client),
        ):
            return redfish.cmd_eject()

    def test_nothing_is_ejected_when_this_apply_mounted_nothing(self) -> None:
        client = FakeClient("On")
        client.resources[ISO_SLOT]["Inserted"] = True
        redfish.signal_marker().touch()
        self.assertEqual(self.run_eject(client), 0)
        self.assertEqual(client.writes, [])
        self.assertFalse(redfish.signal_marker().exists())

    def test_the_recorded_slots_are_ejected(self) -> None:
        client = FakeClient("On")
        client.resources[ISO_SLOT]["Inserted"] = True
        client.resources[SEED_SLOT]["Inserted"] = True
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text(json.dumps([ISO_SLOT, SEED_SLOT]))
        self.assertEqual(self.run_eject(client), 0)
        ejected = [w[1] for w in client.writes]
        self.assertEqual(ejected, [ISO_SLOT + "/Eject", SEED_SLOT + "/Eject"])
        self.assertFalse(redfish.mounted_marker().exists())

    def test_a_failed_eject_keeps_the_marker_for_the_next_run(self) -> None:
        client = FakeClient("On")
        client.resources[ISO_SLOT]["Inserted"] = True
        client.fail_ejects = 1
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text(json.dumps([ISO_SLOT]))
        with self.assertRaises(redfish.RedfishError):
            self.run_eject(client)
        self.assertTrue(redfish.mounted_marker().exists())
        self.assertTrue(redfish.signal_marker().exists())

    def test_a_slot_without_inserted_is_still_ejected(self) -> None:
        client = FakeClient("On")
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text(json.dumps([ISO_SLOT]))
        self.assertEqual(self.run_eject(client), 0)
        self.assertEqual([w[1] for w in client.writes], [ISO_SLOT + "/Eject"])

    def test_an_eject_that_never_completes_keeps_the_markers(self) -> None:
        client = FakeClient("On")
        real = client.call

        def call(method: str, path: str, body: Any = None, timeout: Any = None) -> Any:
            if method == "GET" and path == ISO_SLOT:
                return {**real(method, path), "Inserted": True}
            return real(method, path, body, timeout)

        client.call = call  # type: ignore[method-assign]
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text(json.dumps([ISO_SLOT]))
        with self.assertRaises(redfish.RedfishError):
            self.run_eject(client)
        self.assertTrue(redfish.mounted_marker().exists())

    def test_an_unreadable_marker_ejects_nothing(self) -> None:
        client = FakeClient("On")
        client.resources[ISO_SLOT]["Inserted"] = True
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text('["/x"')
        self.assertEqual(self.run_eject(client), 1)
        self.assertEqual(client.writes, [])


class InstallTests(MarkerBase):
    def run_install(self, client: FakeClient, power_off: str = "false") -> int:
        env = {"REDFISH_POWER_OFF": power_off, "SEED_URL": "http://x/seed.img"}
        with (
            mock.patch.dict(os.environ, env),
            mock.patch.object(redfish, "connect", return_value=client),
        ):
            return redfish.cmd_install()

    def test_without_an_iso_only_the_seed_is_mounted(self) -> None:
        client = FakeClient("Off")
        with mock.patch.dict(os.environ, {"MEDIA_URL": ""}):
            self.assertEqual(self.run_install(client), 0)
        inserts = [w[1] for w in client.writes if w[1].endswith("/Insert")]
        self.assertEqual(inserts, [SEED_SLOT + "/Insert"])
        recorded = json.loads(redfish.mounted_marker().read_text())
        self.assertEqual(recorded, [SEED_SLOT])

    def test_with_nothing_to_mount_the_host_is_only_started(self) -> None:
        client = FakeClient("Off")
        # A BMC without virtual media must not fail a run that mounts nothing.
        del client.resources["/redfish/v1/Managers"]
        with mock.patch.dict(os.environ, {"MEDIA_URL": "", "SEED_URL": ""}):
            with mock.patch.object(redfish, "connect", return_value=client):
                self.assertEqual(redfish.cmd_install(), 0)
        self.assertEqual([w[1] for w in client.writes], [SYSTEM + "/Reset"])
        self.assertFalse(redfish.mounted_marker().exists())
        with mock.patch.object(
            redfish.socket, "create_connection", side_effect=OSError
        ):
            self.assertEqual(redfish.cmd_wait(), 0)

    def test_running_host_is_left_alone(self) -> None:
        client = FakeClient("On")
        self.assertEqual(self.run_install(client), 0)
        self.assertEqual(client.writes, [])
        self.assertFalse(redfish.mounted_marker().exists())

    def test_power_off_option_forces_the_host_off_and_installs(self) -> None:
        client = FakeClient("On")
        self.assertEqual(self.run_install(client, "true"), 0)
        resets = [w[2]["ResetType"] for w in client.writes if w[1].endswith("/Reset")]  # type: ignore[index]
        self.assertEqual(resets, ["ForceOff", "On"])
        self.assertEqual(len([w for w in client.writes if w[1].endswith("/Insert")]), 2)
        self.assertTrue(redfish.mounted_marker().exists())

    def test_off_host_is_installed(self) -> None:
        client = FakeClient("Off")
        self.assertEqual(self.run_install(client), 0)
        self.assertTrue(redfish.mounted_marker().exists())
        self.assertEqual(client.power, "On")

    def test_a_running_host_needs_no_virtual_media(self) -> None:
        client = FakeClient("On")
        client.resources["/redfish/v1/Managers/1"] = {}
        client.system = lambda: {  # type: ignore[method-assign]
            k: v for k, v in FakeClient.system(client).items() if k != "VirtualMedia"
        }
        self.assertEqual(self.run_install(client), 0)
        self.assertEqual(client.writes, [])

    def test_power_off_uses_a_reset_the_bmc_offers(self) -> None:
        client = FakeClient("On")
        action = FakeClient.system(client)["Actions"][redfish.RESET]
        action["ResetType@Redfish.AllowableValues"] = [
            "On",
            "GracefulShutdown",
            "ForceRestart",
        ]
        client.system = lambda: {  # type: ignore[method-assign]
            **FakeClient.system(client),
            "Actions": {redfish.RESET: action},
        }
        with mock.patch.object(redfish, "wait_until"):
            self.assertEqual(self.run_install(client, "true"), 0)
        first = [w[2]["ResetType"] for w in client.writes if w[1].endswith("/Reset")][0]  # type: ignore[index]
        self.assertEqual(first, "GracefulShutdown")

    def test_install_records_the_slots_it_mounted(self) -> None:
        self.assertEqual(self.run_install(FakeClient("Off")), 0)
        slots = json.loads(redfish.mounted_marker().read_text("utf-8"))
        self.assertEqual(slots, [ISO_SLOT, SEED_SLOT])

    def test_a_powering_on_host_is_left_alone(self) -> None:
        for state in ("PoweringOn", "PoweringOff", "Paused", "Unknown", "", None):
            client = FakeClient(state)
            self.assertEqual(self.run_install(client), 0)
            self.assertEqual(client.writes, [])

    def test_a_pending_eject_is_retried_before_a_skipped_install(self) -> None:
        client = FakeClient("On")
        client.resources[ISO_SLOT]["Inserted"] = True
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text(json.dumps([ISO_SLOT]))
        with mock.patch.dict(os.environ, {"REDFISH_EJECT": "true"}):
            self.assertEqual(self.run_install(client), 0)
        self.assertEqual([w[1] for w in client.writes], [ISO_SLOT + "/Eject"])

    def test_a_power_off_that_times_out_is_verified(self) -> None:
        client = FakeClient("On")
        real = client.call

        def call(method: str, path: str, body: Any = None, timeout: Any = None) -> Any:
            result = real(method, path, body, timeout)
            if body and body.get("ResetType") == "ForceOff":
                raise redfish.RedfishTimeout("no answer")
            return result

        client.call = call  # type: ignore[method-assign]
        self.assertEqual(self.run_install(client, "true"), 0)
        self.assertEqual(client.power, "On")

    def test_media_left_by_an_earlier_run_is_ejected_first(self) -> None:
        client = FakeClient("Off")
        client.resources[SEED_SLOT]["Inserted"] = True
        redfish.mounted_marker().write_text(json.dumps([SEED_SLOT]))
        with mock.patch.dict(os.environ, {"MEDIA_URL": "http://x/new.iso"}):
            self.assertEqual(self.run_install(client), 0)
        self.assertEqual(client.writes[0][1], SEED_SLOT + "/Eject")

    def test_a_failed_seed_mount_still_records_the_iso(self) -> None:
        client = FakeClient("Off")
        real = redfish.mount

        def mount(c: Any, path: str, slot: Any, url: str) -> None:
            if path == SEED_SLOT:
                raise redfish.RedfishError("seed refused")
            real(c, path, slot, url)

        with mock.patch.object(redfish, "mount", side_effect=mount):
            with self.assertRaises(redfish.RedfishError):
                self.run_install(client)
        self.assertEqual(
            json.loads(redfish.mounted_marker().read_text("utf-8")), [ISO_SLOT]
        )

    def test_an_unsignalled_marker_survives_a_skipped_install(self) -> None:
        redfish.mounted_marker().touch()
        self.run_install(FakeClient("On"))
        self.assertTrue(redfish.mounted_marker().exists())

    def test_a_failed_eject_retry_fails_the_install(self) -> None:
        redfish.signal_marker().touch()
        redfish.mounted_marker().write_text('["/x"')
        with (
            mock.patch.dict(os.environ, {"REDFISH_EJECT": "true"}),
            self.assertRaises(redfish.RedfishError),
        ):
            self.run_install(FakeClient("On"))
        self.assertTrue(redfish.mounted_marker().exists())

    def test_a_stale_marker_does_not_survive_a_skipped_install(self) -> None:
        redfish.signal_marker().touch()
        redfish.mounted_marker().touch()
        self.run_install(FakeClient("On"))
        self.assertFalse(redfish.mounted_marker().exists())


if __name__ == "__main__":
    raise SystemExit(unittest.main())
