#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Drive a Redfish BMC with standard DMTF calls only: no vendor OEM paths.

Commands (configuration comes from REDFISH_* environment variables):
  discover  print systems and CD/DVD-capable virtual media slots as JSON
  install   mount MEDIA_URL as CD and SEED_URL as floppy/USB (each only when set), never
            touch the boot order, restart the host, wait for power on. A host that is already on
            is left alone, unless REDFISH_POWER_OFF is "true": then it is forced off first
  wait      wait for the install to finish: a POST to REDFISH_PHONE_HOME (cloud-init phone_home),
            else TCP 22 on REDFISH_WAIT_HOST; no-op when neither is set. A timeout fails the run
            when this apply mounted media (the install never finished) and is only a warning
            otherwise (an already installed host never signals)
  eject     eject the media install mounted when REDFISH_EJECT is "true", but only after the
            preceding `wait` received its signal
"""

import argparse
import base64
import hashlib
import http.client
import json
import logging
import os
import socket
import ssl
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any

LOG = logging.getLogger("redfish")
ROOT = "/redfish/v1"
INSERT = "#VirtualMedia.InsertMedia"
EJECT = "#VirtualMedia.EjectMedia"
RESET = "#ComputerSystem.Reset"
# Ways to power a host off, in order of preference, when the BMC lists its allowed resets.
POWER_OFF_RESETS = ("ForceOff", "GracefulShutdown", "PushPowerButton")
RESET_TIMEOUT = 120  # powering a VM off can outlast the default 30s read timeout
CD_TYPES = ("CD", "DVD")
FLOPPY_TYPES = ("Floppy", "USBStick")
FALLBACK_RESETS = ("ForceRestart", "PowerCycle", "GracefulRestart")
RETRIES = 3  # attempts for a GET that hit a 5xx or a dropped connection
RETRY_DELAY = 2.0  # seconds, doubled after each attempt
POLL_INTERVAL = 5.0
HANDLER_TIMEOUT = 10  # seconds a phone-home client may take to send its request


class RedfishError(Exception):
    """A request failed or the BMC does not offer what the install needs."""


class SignalTimeout(RedfishError):
    """No install-finished signal arrived in time. Expected on a host that is already installed."""


class RedfishTimeout(RedfishError):
    """The BMC did not answer in time. The action may still have taken effect."""


class RedfishTransient(RedfishError):
    """A 5xx or a dropped connection: worth retrying a GET, never a write."""


class SameOriginRedirect(urllib.request.HTTPRedirectHandler):
    """Follow redirects within the BMC only: the Authorization header must not travel elsewhere."""

    def redirect_request(
        self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str
    ) -> Any:
        old = urllib.parse.urlsplit(req.full_url)
        new = urllib.parse.urlsplit(urllib.parse.urljoin(req.full_url, newurl))
        if (old.scheme, old.netloc) != (new.scheme, new.netloc):
            raise urllib.error.HTTPError(
                req.full_url, code, f"redirect to {new.netloc} refused", headers, fp
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class Client:
    """Minimal Redfish client using HTTP basic auth, which every BMC accepts."""

    def __init__(
        self, base: str, user: str, password: str, insecure: bool, timeout: float = 30
    ) -> None:
        token = base64.b64encode(f"{user}:{password}".encode()).decode()
        self.base = base.rstrip("/")
        self.timeout = timeout
        self.headers = {
            "Authorization": f"Basic {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        }
        self.context = ssl.create_default_context()
        if insecure:
            self.context.check_hostname = False
            self.context.verify_mode = ssl.CERT_NONE
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPSHandler(context=self.context), SameOriginRedirect
        )

    def call(
        self,
        method: str,
        path: str,
        body: dict[str, Any] | None = None,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        """One request. A GET is retried on a 5xx or a dropped connection; a write never is.

        A write that hit one raises RedfishTransient: it may still have taken effect.
        """
        attempts = RETRIES if method == "GET" else 1
        delay = RETRY_DELAY
        for attempt in range(1, attempts + 1):
            try:
                return self._once(method, path, body, timeout)
            except RedfishTransient as err:
                if method != "GET":
                    raise
                if attempt == attempts:
                    raise
                LOG.warning("%s; retrying in %.0fs", err, delay)
                time.sleep(delay)
                delay *= 2
        raise AssertionError("unreachable")  # the loop returns or raises

    def _once(
        self,
        method: str,
        path: str,
        body: dict[str, Any] | None,
        timeout: float | None,
    ) -> dict[str, Any]:
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(
            self.base + path, data=data, method=method, headers=self.headers
        )
        try:
            with self.opener.open(request, timeout=timeout or self.timeout) as response:
                raw = response.read()
        except urllib.error.HTTPError as err:
            detail = err.read().decode(errors="replace")[:300]
            message = f"{method} {path}: HTTP {err.code} {detail}"
            if err.code >= 500:
                raise RedfishTransient(message) from err
            raise RedfishError(message) from err
        except urllib.error.URLError as err:
            if isinstance(err.reason, TimeoutError):
                raise RedfishTimeout(f"{method} {path}: timed out") from err
            raise RedfishTransient(f"{method} {path}: {err.reason}") from err
        except TimeoutError as err:
            raise RedfishTimeout(f"{method} {path}: timed out") from err
        except (ConnectionError, http.client.HTTPException) as err:
            raise RedfishTransient(f"{method} {path}: {err}") from err
        return json.loads(raw) if raw else {}

    def members(self, path: str) -> list[str]:
        return [
            member["@odata.id"] for member in self.call("GET", path).get("Members", [])
        ]


def pick_system(client: Client, wanted: str) -> tuple[str, dict[str, Any]]:
    """The system whose Id or Name is `wanted`; with no `wanted`, the only system.

    The usual case costs one request for the list and one for the system. Names need one
    request per system, so they are only fetched when the Id does not match.
    """
    paths = client.members(f"{ROOT}/Systems")
    if wanted:
        by_id = [p for p in paths if p.rstrip("/").rsplit("/", 1)[-1] == wanted]
        if len(by_id) == 1:
            return by_id[0], client.call("GET", by_id[0])
    elif len(paths) == 1:
        return paths[0], client.call("GET", paths[0])
    systems = [(path, client.call("GET", path)) for path in paths]
    matches = [
        (path, system)
        for path, system in systems
        if not wanted or wanted in (system.get("Id"), system.get("Name"))
    ]
    if len(matches) != 1:
        available = [
            f"{system.get('Id')} ({system.get('Name')})" for _, system in systems
        ]
        what = f"matching {wanted!r}" if wanted else "(none requested)"
        raise RedfishError(
            f"expected one system {what}, found {len(matches)}; available: {available}; set system_id to an Id or Name"
        )
    return matches[0]


def media_slots(
    client: Client, system: dict[str, Any]
) -> list[tuple[str, dict[str, Any]]]:
    """All virtual media slots. Systems expose VirtualMedia on some BMCs, Managers on others (iLO, OpenBMC)."""
    collections = []
    if "VirtualMedia" in system:
        collections.append(system["VirtualMedia"]["@odata.id"])
    for manager in client.members(f"{ROOT}/Managers"):
        link = client.call("GET", manager).get("VirtualMedia")
        if link:
            collections.append(link["@odata.id"])
    slots = []
    seen: set[str] = set()
    for collection in dict.fromkeys(collections):
        for path in client.members(collection):
            if path in seen:
                continue
            seen.add(path)
            slots.append((path, client.call("GET", path)))
    return slots


def pick_slot(
    slots: list[tuple[str, dict[str, Any]]],
    wanted: str,
    types: tuple[str, ...],
    exclude: frozenset[str] = frozenset(),
) -> tuple[str, dict[str, Any]]:
    """Slot with Id `wanted`, else the first free slot for the earliest of `types`. Skips `exclude`.

    A named slot must advertise one of `types` (when it lists any). Without a name, a slot that
    holds no medium is preferred, so media a user mounted is not ejected; a slot that does is
    used only when no empty one is left, which is what a failed earlier run leaves behind.
    """
    free = [(path, slot) for path, slot in slots if path not in exclude]
    if wanted:
        for path, slot in free:
            offered = slot.get("MediaTypes") or []
            if slot.get("Id") == wanted and (not offered or set(types) & set(offered)):
                return path, slot
    else:
        for inserted in (False, True):
            for media_type in types:
                for path, slot in free:
                    # A slot that does not report Inserted may hold a medium.
                    if (
                        media_type in slot.get("MediaTypes", [])
                        and (slot.get("Inserted") is not False) == inserted
                    ):
                        return path, slot
    raise RedfishError(f"no free virtual media slot for {wanted or '/'.join(types)!r}")


def patch_media(
    client: Client, path: str, body: dict[str, Any], fallback: dict[str, Any]
) -> None:
    """PATCH a slot, retrying with `fallback` when rejected: iLO 4 knows Image, not Inserted."""
    try:
        client.call("PATCH", path, body)
    except (RedfishTimeout, RedfishTransient):
        # The BMC may still be acting on it: a second request would race the first.
        raise
    except RedfishError as err:
        LOG.warning("PATCH with %s failed: %s", sorted(body), err)
        client.call("PATCH", path, fallback)


def eject(client: Client, path: str, slot: dict[str, Any]) -> None:
    target = slot.get("Actions", {}).get(EJECT, {}).get("target")
    if target:
        client.call("POST", target, {})
    else:
        patch_media(client, path, {"Inserted": False}, {"Image": None})
    # EjectMedia may only accept the request (202), so wait until the slot lets go of the medium.
    wait_until(
        lambda: client.call("GET", path).get("Inserted") is not True,
        f"ejection from {path}",
        float(os.environ.get("REDFISH_TIMEOUT", "900")),
    )


def wait_inserted(client: Client, path: str) -> None:
    """InsertMedia may only accept the request (202), so wait until the slot holds the medium.

    A BMC that does not report Inserted at all is taken at its word.
    """
    wait_until(
        lambda: client.call("GET", path).get("Inserted") is not False,
        f"media in {path}",
        float(os.environ.get("REDFISH_TIMEOUT", "900")),
    )


def mount(client: Client, path: str, slot: dict[str, Any], url: str) -> None:
    """Prefer InsertMedia. Some BMCs reject Inserted/WriteProtected, so retry with Image only."""
    if slot.get("Inserted") is not False:
        LOG.info("ejecting current media from %s", path)
        try:
            eject(client, path, slot)
        except (RedfishTimeout, RedfishTransient):
            raise
        except RedfishError as err:
            # Without Inserted the slot may simply be empty, which some BMCs refuse to eject.
            if slot.get("Inserted"):
                raise
            LOG.info("nothing ejected from %s: %s", path, err)
    target = slot.get("Actions", {}).get(INSERT, {}).get("target")
    if not target:
        LOG.info("no InsertMedia action on %s, patching Image", path)
        patch_media(client, path, {"Image": url, "Inserted": True}, {"Image": url})
        wait_inserted(client, path)
        return
    last: RedfishError | None = None
    for payload in (
        {"Image": url, "Inserted": True, "WriteProtected": True},
        {"Image": url},
    ):
        try:
            client.call("POST", target, payload)
        except (RedfishTimeout, RedfishTransient):
            # The BMC may still be inserting: a second request would race the first.
            raise
        except RedfishError as err:
            LOG.warning("InsertMedia with %s failed: %s", sorted(payload), err)
            last = err
            continue
        wait_inserted(client, path)
        return
    raise RedfishError(f"InsertMedia failed on {path}") from last


def restart(
    client: Client,
    system_path: str,
    system: dict[str, Any],
    preferred: str,
    timeout: float,
) -> None:
    """Restart the host so the new media apply.

    "PowerCycle" falls back to ForceOff then On when the BMC does not offer it (sushy-tools on
    libvirt does not). A plain reset can keep the running QEMU process, so a cold start is the
    reliable way to pick up boot settings changed while the host was already on.
    """
    action = system.get("Actions", {}).get(RESET, {})
    allowed = action.get("ResetType@Redfish.AllowableValues", [])
    target = action.get("target", f"{system_path}/Actions/ComputerSystem.Reset")

    def post(reset: str, verified: bool = False) -> None:
        """`verified`: the caller checks the power state afterwards, so a slow BMC is not an error."""
        LOG.info("ComputerSystem.Reset %s", reset)
        try:
            client.call(
                "POST",
                target,
                {"ResetType": reset},
                timeout=max(RESET_TIMEOUT, client.timeout),
            )
        except (RedfishTimeout, RedfishTransient):
            if not verified:
                raise
            LOG.warning("%s gave no answer; checking the power state instead", reset)

    if system.get("PowerState") == "Off":
        post("On", verified=True)
    elif (
        preferred == "PowerCycle"
        and allowed
        and "PowerCycle" not in allowed
        and any(r in allowed for r in POWER_OFF_RESETS)
    ):
        post(next(r for r in POWER_OFF_RESETS if r in allowed), verified=True)
        wait_until(
            lambda: client.call("GET", system_path).get("PowerState") == "Off",
            "power off",
            timeout,
        )
        post("On", verified=True)
    elif not allowed or preferred in allowed:
        post(preferred)
    else:
        reset = next((r for r in FALLBACK_RESETS if r in allowed), None)
        if reset is None:
            raise RedfishError(f"no usable reset type in {allowed}")
        post(reset)


def wait_until(
    check: Any, what: str, timeout: float, error: type[RedfishError] = RedfishError
) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            if check():
                return
        except (RedfishTimeout, RedfishTransient) as err:
            # A BMC that restarts or drops a request must not fail the apply while time is left.
            # A refused request (401, 404, ...) will not get better, so it fails at once.
            LOG.warning("waiting for %s: %s", what, err)
        time.sleep(POLL_INTERVAL)
    raise error(f"timed out after {timeout:.0f}s waiting for {what}")


def connect() -> Client:
    try:
        return Client(
            os.environ["REDFISH_URL"],
            os.environ["REDFISH_USERNAME"],
            os.environ["REDFISH_PASSWORD"],
            os.environ.get("REDFISH_INSECURE") == "true",
            float(os.environ.get("REDFISH_HTTP_TIMEOUT", "30")),
        )
    except KeyError as err:
        raise RedfishError(f"missing environment variable {err}") from err


def cmd_discover() -> int:
    client = connect()
    out = []
    for path in client.members(f"{ROOT}/Systems"):
        system = client.call("GET", path)
        slots = [
            {
                "path": p,
                "id": s.get("Id"),
                "media_types": s.get("MediaTypes"),
                "inserted": s.get("Inserted"),
                "insert_action": INSERT in s.get("Actions", {}),
            }
            for p, s in media_slots(client, system)
        ]
        out.append(
            {
                "system": path,
                "id": system.get("Id"),
                "name": system.get("Name"),
                "power": system.get("PowerState"),
                "slots": slots,
            }
        )
    json.dump(out, sys.stdout, indent=2)
    print()
    return 0


def recorded_slots() -> list[str]:
    """Slots the mounted marker names; empty without a marker."""
    try:
        text = mounted_marker().read_text("utf-8")
        return [p for p in json.loads(text) if p] if text else []
    except FileNotFoundError:
        return []
    except ValueError as err:
        raise RedfishError(
            f"the mounted-media marker is unreadable: eject the media by hand, then remove {mounted_marker()}"
        ) from err


def cmd_install() -> int:
    env = os.environ
    client = connect()
    system_path, system = pick_system(client, env.get("REDFISH_SYSTEM", ""))
    timeout = float(env.get("REDFISH_TIMEOUT", "900"))
    # Both markers together mean the install finished but its media may not have been ejected,
    # for example because the eject failed. Retry it before the markers are reset.
    finished = signal_marker().exists()
    if finished and mounted_marker().exists() and cmd_eject() != 0:
        raise RedfishError(
            f"cannot retry the eject: eject the media by hand, then remove {mounted_marker()}"
        )
    signal_marker().unlink(missing_ok=True)
    # Only an explicit Off is safe: On, PoweringOn, Paused, Unknown, a missing state and the
    # like all mean the host may be running.
    powered_on = system.get("PowerState") != "Off"
    if powered_on and env.get("REDFISH_POWER_OFF") != "true":
        # An installed disk must win and nothing here sets the boot order, so a running
        # host would just be rebooted into whatever it already runs. This comes before the
        # slot lookup so a BMC without virtual media does not fail a run that mounts nothing.
        LOG.warning(
            "host is not reported as Off: nothing mounted and not restarted. Power it off "
            "first, or set power_off_before_install, to reinstall it"
        )
        # A mounted marker without a signal is an install that never reported back. It is kept
        # so that `wait` keeps failing instead of passing this off as an installed host.
        if finished:
            mounted_marker().unlink(missing_ok=True)
        return 0
    # Empty what an earlier run left mounted first: otherwise another empty slot would be
    # picked, and the firmware could boot the old installer.
    for path in recorded_slots():
        slot = client.call("GET", path)
        if slot.get("Inserted") is not False:
            LOG.info("ejecting media left by an earlier run from %s", path)
            eject(client, path, slot)
    # This run decides again what is mounted.
    mounted_marker().unlink(missing_ok=True)
    media_url = env.get("MEDIA_URL", "")
    seed_url = env.get("SEED_URL", "")
    # With nothing to mount the host is only restarted, so virtual media is not needed.
    slots = media_slots(client, system) if media_url or seed_url else []
    # Pick both slots before any write, so a missing floppy slot fails before media is ejected.
    mounts = []
    if media_url:
        mounts.append((*pick_slot(slots, env.get("MEDIA_SLOT", ""), CD_TYPES), media_url))
    if seed_url:
        taken = frozenset(path for path, _, _ in mounts)
        seed = pick_slot(slots, env.get("SEED_SLOT", ""), FLOPPY_TYPES, taken)
        mounts.append((*seed, seed_url))
    if powered_on:
        LOG.warning("host is on and power_off_before_install is set: powering it off")
        action = system.get("Actions", {}).get(RESET, {})
        allowed = action.get("ResetType@Redfish.AllowableValues", [])
        off = next((r for r in POWER_OFF_RESETS if not allowed or r in allowed), None)
        if off is None:
            raise RedfishError(
                f"the BMC offers none of {'/'.join(POWER_OFF_RESETS)} to power the host off"
            )
        reset_target = action.get(
            "target", f"{system_path}/Actions/ComputerSystem.Reset"
        )
        try:
            client.call(
                "POST",
                reset_target,
                {"ResetType": off},
                timeout=max(RESET_TIMEOUT, client.timeout),
            )
        except (RedfishTimeout, RedfishTransient):
            # A slow BMC may have done it: the power state below decides.
            LOG.warning("%s gave no answer; checking the power state instead", off)
        wait_until(
            lambda: client.call("GET", system_path).get("PowerState") == "Off",
            "power off",
            timeout,
        )
        system = client.call("GET", system_path)
    # The slots are recorded as each mount succeeds, so that a failure halfway still lets
    # eject empty exactly what was mounted, not whatever is free by then.
    mounted: list[str] = []
    for path, slot, url in mounts:
        mount(client, path, slot, url)
        mounted.append(path)
        mounted_marker().write_text(json.dumps(mounted), encoding="utf-8")
    restart(
        client, system_path, system, env.get("REDFISH_RESET", "ForceRestart"), timeout
    )
    wait_until(
        lambda: client.call("GET", system_path).get("PowerState") == "On",
        "power on",
        timeout,
    )
    return 0


def same_host(sent: str, wanted: str) -> bool:
    """Host names match on their first label, ignoring case."""
    return sent.split(".")[0].lower() == wanted.split(".")[0].lower()


def wait_phone_home(url: str, hostname: str, timeout: float) -> None:
    """Listen on the host:port of `url` until the guest POSTs to its path (cloud-init phone_home)."""
    parts = urllib.parse.urlsplit(url)
    path = parts.path or "/"
    done = False

    class Handler(BaseHTTPRequestHandler):
        # Bounds every read of one request: a client that connects and goes quiet must not
        # hold the listener past the deadline.
        timeout = HANDLER_TIMEOUT

        def do_POST(self) -> None:
            nonlocal done
            try:
                length = int(self.headers.get("Content-Length") or 0)
                if length < 0:
                    # read() treats a negative size as "everything", which would defeat the bound.
                    raise ValueError("negative Content-Length")
                body = self.rfile.read(min(length, 65536)).decode(errors="replace")
            except (ValueError, OSError):
                self.send_response(400)
                self.end_headers()
                return
            fields = urllib.parse.parse_qs(body)
            # The installer makes its own instance id, so match the host name instead.
            sent = fields.get("hostname", [""])[0]
            ok = self.path.split("?")[0] == path and (
                not hostname or same_host(sent, hostname)
            )
            self.send_response(200 if ok else 403)
            self.end_headers()
            if ok:
                LOG.info("phone-home from %s (host %s)", self.client_address[0], sent)
                done = True
            else:
                LOG.warning("ignored phone-home to %s from host %r", self.path, sent)

        def log_message(self, *_: Any) -> None:
            pass

    try:
        # Bound right after the host powers on, long before an installer finishes;
        # HTTPServer sets SO_REUSEADDR.
        server = HTTPServer((parts.hostname or "", parts.port or 80), Handler)
    except OSError as err:
        raise RedfishError(f"cannot listen on {parts.netloc}: {err}") from err
    server.timeout = 1
    LOG.info("waiting for phone-home on %s", url)
    deadline = time.monotonic() + timeout
    try:
        while not done and time.monotonic() < deadline:
            server.handle_request()
    finally:
        server.server_close()
    if not done:
        raise SignalTimeout(
            f"timed out after {timeout:.0f}s waiting for phone-home on {url}"
        )


def marker_dir() -> Path:
    """A per-user directory only this user can enter, so nobody else can plant or read a marker."""
    path = Path(tempfile.gettempdir()) / f"redfish-{os.getuid()}"
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not path.is_dir() or path.is_symlink() or info.st_uid != os.getuid():
        raise RedfishError(f"{path} is not a private directory of this user")
    path.chmod(0o700)
    return path


def marker(kind: str) -> Path:
    # Keyed by the machine, not the media: a changed MEDIA_URL must still find what an earlier
    # run left mounted.
    key = "|".join(
        os.environ.get(name, "") for name in ("REDFISH_URL", "REDFISH_SYSTEM")
    )
    digest = hashlib.sha256(key.encode()).hexdigest()[:16]
    return marker_dir() / f"{kind}-{digest}"


def signal_marker() -> Path:
    """File that tells `eject` the install-finished signal arrived in the preceding `wait`."""
    return marker("signal")


def mounted_marker() -> Path:
    """File that tells `wait` this apply mounted media, so a missing signal is a failure."""
    return marker("mounted")


def wait_signal() -> bool:
    """Block until the install-finished signal. False if there is none to wait for."""
    timeout = float(os.environ.get("REDFISH_TIMEOUT", "900"))
    phone_home = os.environ.get("REDFISH_PHONE_HOME", "")
    if phone_home:
        wait_phone_home(
            phone_home, os.environ.get("REDFISH_PHONE_HOME_HOSTNAME", ""), timeout
        )
        return True
    host = os.environ.get("REDFISH_WAIT_HOST", "")
    if not host:
        return False

    def ssh_open() -> bool:
        try:
            socket.create_connection((host, 22), timeout=5).close()
        except OSError:
            return False
        return True

    wait_until(ssh_open, f"{host}:22", timeout, SignalTimeout)
    return True


def cmd_wait() -> int:
    marker = signal_marker()
    marker.unlink(missing_ok=True)
    try:
        if wait_signal():
            marker.touch()
    except SignalTimeout as err:
        if mounted_marker().exists():
            # This apply mounted the media and the install never reported back: a host that
            # still boots its old disk, or an installer that failed. Do not report success.
            LOG.error(
                "%s; the media stays mounted for inspection. Power the host off and apply "
                "again to reinstall it",
                err,
            )
            return 1
        # A host that was already installed never sends the signal.
        LOG.warning(
            "%s; this apply mounted no media, so this is not a failure", err
        )
    return 0


def cmd_eject() -> int:
    env = os.environ
    if env.get("REDFISH_EJECT") != "true":
        return 0
    if not (env.get("REDFISH_PHONE_HOME") or env.get("REDFISH_WAIT_HOST")):
        LOG.warning(
            "not ejecting: set phone_home_url or wait_for_host, "
            "the signal that the install finished"
        )
        return 0
    marker = signal_marker()
    if not marker.exists():
        LOG.info("not ejecting: no install-finished signal was received")
        return 0
    # A signal from a host this apply never installed (it was already running, or its SSH
    # port was already open) says nothing about media that someone else may have mounted.
    if not mounted_marker().exists():
        marker.unlink(missing_ok=True)
        LOG.info("not ejecting: this apply mounted nothing")
        return 0
    try:
        wanted = [p for p in json.loads(mounted_marker().read_text("utf-8")) if p]
    except ValueError:
        # Fail closed: guessing a slot could eject media that someone else mounted.
        LOG.error(
            "not ejecting: the mounted-media marker is unreadable; eject the media by hand"
        )
        return 1
    client = connect()
    if not wanted:
        # A marker without slots comes from an older run: find the slots again.
        _, system = pick_system(client, env.get("REDFISH_SYSTEM", ""))
        slots = media_slots(client, system)
        iso_path, _ = pick_slot(slots, env.get("MEDIA_SLOT", ""), CD_TYPES)
        wanted = [iso_path]
        if env.get("SEED_URL"):
            wanted.append(
                pick_slot(
                    slots, env.get("SEED_SLOT", ""), FLOPPY_TYPES, frozenset({iso_path})
                )[0]
            )
    for path in wanted:
        # Re-read: the slot may already be empty, and eject needs its current actions.
        slot = client.call("GET", path)
        # As in wait_inserted, a BMC that does not report Inserted may still hold the medium.
        if slot.get("Inserted") is not False:
            LOG.info("ejecting %s", path)
            eject(client, path, slot)
    # Only now: a failed eject leaves both markers so that the next run tries again.
    mounted_marker().unlink(missing_ok=True)
    marker.unlink(missing_ok=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("command", choices=("discover", "install", "wait", "eject"))
    args = parser.parse_args()
    logging.basicConfig(
        level=logging.INFO, stream=sys.stderr, format="%(levelname)s %(message)s"
    )
    commands = {
        "discover": cmd_discover,
        "install": cmd_install,
        "wait": cmd_wait,
        "eject": cmd_eject,
    }
    try:
        return commands[args.command]()
    except RedfishError as err:
        LOG.error("%s", err)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
