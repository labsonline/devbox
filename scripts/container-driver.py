#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Drive Apple's `container` CLI from Terraform for the `apple` container backend.

The spec is JSON, read from the environment variable named by --spec-env (default SPEC).
Every operation is idempotent: it converges on the spec and does nothing when the
resource already matches (a hash of the spec is kept in the `tf.spec` label).
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import hashlib
import ipaddress
import json
import logging
import os
import shutil
import subprocess  # nosec B404 - the driver's whole job is running the container CLI
import sys
import tempfile
import time
from collections.abc import Iterator
from pathlib import Path
from typing import Any

LOG = logging.getLogger("container-driver")


class DriverError(Exception):
    """Something the driver cannot tell or cannot do. Never read as "nothing there"."""


HASH_LABEL = "tf.spec"
CLI = "container"


def spec_hash(spec: dict[str, Any]) -> str:
    """Stable short hash of a spec."""
    blob = json.dumps(spec, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(blob).hexdigest()[:16]


def derived_image_tag(name: str, spec: dict[str, Any]) -> str:
    """Tag of the image that carries the uploads of a container.

    The base image, its revision and the platform are part of the hash: a rebuilt
    base keeps its reference, so the revision is what forces the derived image to be
    built again when the uploads are unchanged.
    """
    key = {
        "image": spec["image"],
        "platform": spec.get("platform"),
        "revision": spec.get("image_revision"),
        "uploads": spec["uploads"],
    }
    return f"tf-{name}:{spec_hash(key)}"


def dockerfile(base: str, uploads: list[dict[str, Any]]) -> str:
    """Dockerfile that copies every upload over `base`; works for distroless images."""
    lines = [f"FROM {base}"]
    for index, upload in enumerate(uploads):
        owner = (
            f" --chown={upload['uid']}:{upload['gid']}"
            if upload.get("uid") is not None
            else ""
        )
        # Each upload is staged as a tree rooted at `/`, so modes come from the context
        # (a `--chmod` would also be applied to the parent directories it creates).
        lines.append(f"COPY{owner} t{index}/ /")
    return "\n".join(lines) + "\n"


def network_arg(network: dict[str, Any], container: str = "") -> str:
    """`--network` value: name plus one alias option per alias.

    The container's own name already resolves, and Apple's container rejects it as an alias.
    """
    aliases = [alias for alias in network.get("aliases", []) if alias != container]
    return ",".join([network["name"], *[f"alias={alias}" for alias in aliases]])


def run_args(
    spec: dict[str, Any],
    image: str,
    detach: bool,
    env_file: Path | None = None,
) -> list[str]:
    """Arguments for `container run` (after the executable name).

    Environment values may be secrets, so they go in `env_file` (see `env_file_for`)
    instead of `-e` arguments that every local user can read in the process list.
    """
    args = ["run", "--name", spec["name"], "-l", f"{HASH_LABEL}={spec['hash']}"]
    args += ["-d"] if detach else ["--rm"]
    if spec.get("platform"):
        args += ["--platform", spec["platform"]]
        if spec["platform"].endswith("amd64"):
            args += ["--rosetta"]
    if spec.get("user"):
        args += ["-u", spec["user"]]
    if env_file is not None:
        args += ["--env-file", str(env_file)]
    for key, value in sorted(spec.get("labels", {}).items()):
        args += ["-l", f"{key}={value}"]
    for cap in spec.get("cap_add", []):
        args += ["--cap-add", cap]
    for cap in spec.get("cap_drop", []):
        args += ["--cap-drop", cap]
    if spec.get("read_only"):
        args += ["--read-only"]
    for path in spec.get("tmpfs", []):
        args += ["--tmpfs", path]
    for volume in spec.get("volumes", []):
        suffix = ":ro" if volume.get("read_only") else ""
        args += ["-v", f"{volume['source']}:{volume['target']}{suffix}"]
    for port in spec.get("ports", []):
        ip = port.get("ip") or ""
        # An IPv6 address needs brackets so its colons are not read as port separators.
        bare = ":" in ip and not ip.startswith("[")
        host = f"[{ip}]:" if bare else f"{ip}:" if ip else ""
        args += [
            "-p",
            f"{host}{port['external']}:{port['internal']}/{port.get('protocol', 'tcp')}",
        ]
    for network in spec.get("networks", []):
        args += ["--network", network_arg(network, spec["name"])]
    if spec.get("entrypoint"):
        args += ["--entrypoint", spec["entrypoint"][0]]
    args.append(image)
    if spec.get("entrypoint") and len(spec["entrypoint"]) > 1:
        args += spec["entrypoint"][1:]
    args += spec.get("command", [])
    return args


def health_command(test: list[str]) -> list[str]:
    """Command executed inside the container for a Docker-style healthcheck test."""
    if not test or test[0] == "NONE":
        return []
    if test[0] == "CMD-SHELL":
        return ["sh", "-c", test[1]]
    if test[0] == "CMD":
        return test[1:]
    return test


@contextlib.contextmanager
def env_file_for(spec: dict[str, Any]) -> Iterator[Path | None]:
    """A 0600 `--env-file` with the spec's environment, deleted afterwards.

    The CLI reads `KEY=VALUE` lines literally: quotes are kept and nothing is expanded.
    A value cannot hold a newline, so one is refused.
    """
    env = spec.get("env") or {}
    if not env:
        yield None
        return
    for key, value in env.items():
        if (
            "\n" in value
            or "\r" in value
            or "\n" in key
            or "\r" in key
            or "=" in key
            or not key
        ):
            raise SystemExit(
                f"{spec['name']}: environment variable {key!r} cannot be written to an env file"
            )
    descriptor, name = tempfile.mkstemp(prefix="tf-env-")  # created 0600
    path = Path(name)
    try:
        with os.fdopen(descriptor, "w") as handle:
            for key, value in sorted(env.items()):
                handle.write(f"{key}={value}\n")
        yield path
    finally:
        path.unlink(missing_ok=True)


def parse_duration(value: str | None, default: float) -> float:
    """Seconds from a Go-style duration such as `30s`, `1m30s` or `500ms`.

    Raises ValueError for anything else, so a typo is reported instead of a traceback.
    """
    if not value:
        return default
    units = {"ms": 0.001, "s": 1.0, "m": 60.0, "h": 3600.0}
    total, number, index = 0.0, "", 0
    while index < len(value):
        char = value[index]
        if char.isdigit() or char == ".":
            number += char
            index += 1
            continue
        unit = "ms" if value.startswith("ms", index) else char
        if unit not in units or not number:
            raise ValueError(f"invalid duration {value!r}")
        try:
            total += float(number) * units[unit]
        except ValueError:
            raise ValueError(f"invalid duration {value!r}") from None
        number = ""
        index += len(unit)
    if number:
        raise ValueError(f"invalid duration {value!r}: a number needs a unit")
    return total


def cli(
    *args: str,
    check: bool = True,
    quiet: bool = False,
    timeout: float | None = None,
    env: dict[str, str] | None = None,
    stdin: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run the container CLI with an argument list.

    A command that outlives `timeout` seconds is killed and reported as failed (124).
    """
    # Secrets travel in an env file, never in arguments, so the arguments are safe to log.
    LOG.debug("%s %s", CLI, " ".join(args))
    try:
        result = subprocess.run(
            [CLI, *args],
            capture_output=True,
            text=True,
            check=False,
            env={**os.environ, **env} if env else None,
            input=stdin,
            timeout=timeout,
        )  # nosec B603 - argument list, no shell
    except subprocess.TimeoutExpired:
        result = subprocess.CompletedProcess(
            [CLI, *args], 124, "", f"timed out after {timeout}s"
        )
    if check and result.returncode != 0:
        LOG.error(
            "%s %s failed: %s",
            CLI,
            args[0],
            result.stderr.strip() or result.stdout.strip(),
        )
        raise SystemExit(result.returncode)
    if not quiet and result.stderr.strip():
        LOG.info("%s", result.stderr.strip())
    return result


# Markers in the CLI's error output that mean "could not ask", not "does not exist".
UNREACHABLE = (
    "xpc connection",
    "not running",
    "permission denied",
    "connection refused",
)


def inspect(kind: str, name: str) -> dict[str, Any] | None:
    """First inspect entry, or None when the object is missing."""
    command = ["inspect", name] if kind == "container" else [kind, "inspect", name]
    result = cli(*command, check=False, quiet=True)
    if result.returncode != 0:
        # A missing object is absence; a daemon that is down or a refused connection is not,
        # and treating it as absence would skip a delete and report success.
        if any(m in result.stderr.lower() for m in UNREACHABLE):
            LOG.error(
                "cannot inspect %s %s: %s", kind, name, result.stderr.strip()[-300:]
            )
            raise SystemExit(1)
        return None
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        return None
    return data[0] if data else None


def labels_of(entry: dict[str, Any]) -> dict[str, str]:
    """Labels of an inspect entry, whatever the object kind."""
    configuration = entry.get("configuration", entry)
    return configuration.get("labels") or {}


def container_state(entry: dict[str, Any]) -> str:
    """Lifecycle state (`running`, `stopped`, ...) from a container inspect entry."""
    status = entry.get("status")
    return str(status.get("state") if isinstance(status, dict) else status).lower()


def ensure_network(spec: dict[str, Any]) -> None:
    """Create the network when missing."""
    if inspect("network", spec["name"]) is not None:
        return
    args = ["network", "create"]
    if spec.get("subnet"):
        args += ["--subnet", spec["subnet"]]
    for key, value in sorted(spec.get("labels", {}).items()):
        args += ["--label", f"{key}={value}"]
    cli(*args, spec["name"])


def ensure_volume(spec: dict[str, Any]) -> None:
    """Create the volume when missing; hand it to its owner every time.

    Running the chown on each apply repairs a volume whose first chown failed or
    whose owner changed; it is idempotent and cheap.
    """
    if inspect("volume", spec["name"]) is None:
        args = ["volume", "create"]
        for key, value in sorted(spec.get("labels", {}).items()):
            args += ["--label", f"{key}={value}"]
        cli(*args, spec["name"])
    owner = spec.get("owner")
    if owner:
        # New volumes are root-owned; non-root containers need the owner set first.
        cli(
            "run",
            "--rm",
            "-u",
            "0:0",
            "-v",
            f"{spec['name']}:/data",
            spec["chown_image"],
            "chown",
            owner,
            "/data",
        )


def ensure_image(spec: dict[str, Any]) -> None:
    """Pull, or build when a context is given."""
    if spec.get("context"):
        args = [
            "build",
            "--progress",
            "plain",
            "-t",
            spec["name"],
            "-f",
            spec.get("dockerfile") or f"{spec['context']}/Dockerfile",
        ]
        if spec.get("target"):
            args += ["--target", spec["target"]]
        if spec.get("platform"):
            args += ["--platform", spec["platform"]]
        for key, value in sorted(spec.get("build_args", {}).items()):
            args += ["--build-arg", f"{key}={value}"]
        cli(*args, spec["context"])
        return
    cli(
        "image",
        "pull",
        *(["--platform", spec["platform"]] if spec.get("platform") else []),
        spec["name"],
    )


def stage_upload(tree: Path, upload: dict[str, Any]) -> None:
    """Write one upload at its target path under `tree`: directories 0755, file as asked."""
    target = tree / upload["target"].lstrip("/")
    # "..", or a symlink in the tree, must not carry a write out of the build context.
    root = tree.resolve()
    if root not in target.resolve().parents:
        LOG.error("upload target %r is outside the image root", upload["target"])
        raise SystemExit(1)
    target.parent.mkdir(parents=True, exist_ok=True)
    for directory in [target.parent, *target.parent.parents]:
        if tree in (directory, *directory.parents):
            directory.chmod(0o755)
    target.write_bytes(base64.b64decode(upload["content_b64"]))
    target.chmod(int(upload.get("mode") or "0644", 8))


def derived_images(name: str) -> list[str]:
    """References of the derived images (`tf-<name>:*`) of a container."""
    result = cli("image", "list", "--format", "json", check=False, quiet=True)
    try:
        entries = json.loads(result.stdout)
    except json.JSONDecodeError:
        return []
    prefix = f"tf-{name}:"
    found = []
    for entry in entries:
        reference = str(entry.get("configuration", entry).get("name", ""))
        if reference.rsplit("/", 1)[-1].startswith(prefix):
            found.append(reference)
    return found


def prune_derived_images(name: str, keep: str | None = None) -> None:
    """Delete the derived images of a container, except `keep`."""
    for reference in derived_images(name):
        if keep is None or reference.rsplit("/", 1)[-1] != keep:
            cli("image", "delete", reference, check=False, quiet=True)


def build_derived_image(spec: dict[str, Any]) -> str:
    """Image with the uploads copied in; returns its tag."""
    tag = derived_image_tag(spec["name"], spec)
    if inspect("image", tag) is not None:
        return tag
    with tempfile.TemporaryDirectory(prefix="tf-container-") as context:
        root = Path(context)
        for index, upload in enumerate(spec["uploads"]):
            stage_upload(root / f"t{index}", upload)
        (root / "Dockerfile").write_text(dockerfile(spec["image"], spec["uploads"]))
        args = ["build", "--progress", "plain", "-t", tag]
        if spec.get("platform"):
            args += ["--platform", spec["platform"]]
        cli(*args, context)
    prune_derived_images(spec["name"], keep=tag)
    return tag


def is_running(name: str) -> bool:
    """Whether the container exists and is running."""
    entry = inspect("container", name)
    return entry is not None and container_state(entry) == "running"


def wait_healthy(spec: dict[str, Any]) -> None:
    """Emulate a Docker healthcheck by polling `container exec`.

    Gives up at once when the container has exited, and does nothing when the spec
    sets `wait` to false.
    """
    if not spec.get("wait", True):
        return
    health = spec.get("healthcheck")
    command = health_command(health["test"]) if health else []
    if not command:
        if not is_running(spec["name"]):
            LOG.error("%s is not running", spec["name"])
            raise SystemExit(1)
        return
    try:
        interval = parse_duration(health.get("interval"), 30.0)
        timeout = parse_duration(spec.get("wait_timeout"), 300.0)
        start_period = parse_duration(health.get("start_period"), 0.0)
        probe_timeout = parse_duration(health.get("timeout"), 30.0)
    except ValueError as error:
        LOG.error("%s: %s", spec["name"], error)
        raise SystemExit(2) from None
    retries = int(health.get("retries") or 3)
    time.sleep(start_period)
    deadline, failures = time.monotonic() + timeout, 0
    while time.monotonic() < deadline:
        probe = cli(
            "exec",
            spec["name"],
            *command,
            check=False,
            quiet=True,
            timeout=probe_timeout,
        )
        if probe.returncode == 0:
            return
        if not is_running(spec["name"]):
            LOG.error("%s exited while waiting for it to become healthy", spec["name"])
            raise SystemExit(1)
        failures += 1
        if failures >= retries and time.monotonic() + interval >= deadline:
            break
        time.sleep(min(interval, 5.0))
    LOG.error("%s did not become healthy within %ss", spec["name"], timeout)
    raise SystemExit(1)


def wait_or_clean_up(spec: dict[str, Any]) -> None:
    """Wait for health; on failure keep the container's logs and remove it.

    Terraform skips destroy provisioners for a resource whose creation failed, so a
    container left running here would be orphaned.
    """
    try:
        wait_healthy(spec)
    except SystemExit:
        logs = cli("logs", spec["name"], check=False, quiet=True)
        LOG.error(
            "last output of %s:\n%s",
            spec["name"],
            "\n".join((logs.stdout + logs.stderr).splitlines()[-30:]),
        )
        if not os.environ.get(
            "CONTAINER_DRIVER_KEEP"
        ):  # set it to inspect a failed container
            remove_container(spec["name"])
        raise


def remove_container(name: str) -> None:
    """Stop and delete a container when present."""
    if inspect("container", name) is None:
        return
    cli("stop", name, check=False, quiet=True)  # an exited container cannot stop
    cli("delete", name)


def ensure_container(spec: dict[str, Any]) -> None:
    """Converge a long-running container, or run a one-shot to completion."""
    spec["hash"] = spec_hash(
        {key: value for key, value in spec.items() if key != "hash"}
    )
    image = build_derived_image(spec) if spec.get("uploads") else spec["image"]
    if not spec.get("must_run", True):
        remove_container(spec["name"])
        with env_file_for(spec) as env_file:
            result = cli(*run_args(spec, image, False, env_file), check=False)
        sys.stdout.write(result.stdout)
        if result.returncode != 0:
            LOG.error("%s exited with %s", spec["name"], result.returncode)
            raise SystemExit(result.returncode)
        return
    existing = inspect("container", spec["name"])
    if existing is not None and labels_of(existing).get(HASH_LABEL) == spec["hash"]:
        if container_state(existing) == "running":
            wait_or_clean_up(spec)
            return
    remove_container(spec["name"])
    with env_file_for(spec) as env_file:
        cli(*run_args(spec, image, True, env_file))
    wait_or_clean_up(spec)


def delete_existing(kind: str, name: str) -> None:
    """Delete an object that exists; any failure to delete it is an error.

    A missing object is fine, so only an object that inspect finds is deleted, and
    then the delete must succeed (for example a network still in use must fail).
    """
    if inspect(kind, name) is not None:
        cli(kind, "delete", name)


def destroy(kind: str, spec: dict[str, Any]) -> None:
    """Remove the object; a missing object is fine, a failing delete is not."""
    if kind == "container":
        remove_container(spec["name"])
        if spec.get("uploads"):
            prune_derived_images(spec["name"])
    elif kind in ("network", "volume"):
        delete_existing(kind, spec["name"])
    elif kind == "cluster":
        destroy_cluster(spec)
    elif kind == "image" and not spec.get("keep_locally"):
        delete_existing("image", spec["name"])


# MARK: - cluster (container cluster)

NODE_MANIFESTS = "/etc/kubernetes/manifests"
APISERVER_MANIFEST = f"{NODE_MANIFESTS}/kube-apiserver.yaml"
AUDIT_POLICY_DIR = "/etc/kubernetes/policies"
AUDIT_POLICY_PATH = f"{AUDIT_POLICY_DIR}/audit-policy.yaml"
AUDIT_LOG_DIR = "/var/log/kubernetes"


def cluster_args(spec: dict[str, Any]) -> list[str]:
    """Arguments of `container cluster create` for a cluster spec."""
    args = ["cluster", "create", "--name", spec["name"]]
    for flag, key in (
        ("--cpus", "cpus"),
        ("--memory", "memory"),
        ("--node-image", "node_image"),
        ("--scheme", "scheme"),
        ("--max-concurrent-downloads", "max_concurrent_downloads"),
    ):
        if spec.get(key) is not None:
            args += [flag, str(spec[key])]
    if spec.get("cni_none"):
        args += ["--cni", "NONE"]
    for group in spec.get("workers") or []:
        count = group.get("count")
        parts = [f"count={1 if count is None else count}"]
        # Explicit zeros and empty strings go to the CLI, which rejects them, instead of being dropped.
        parts += [
            f"{key}={group[key]}"
            for key in ("cpus", "memory")
            if group.get(key) is not None
        ]
        args += ["--workers", ",".join(parts)]
    if spec.get("shared_image_store"):
        args.append("--shared-image-store")
    return args


def kubeconfig_env(spec: dict[str, Any]) -> dict[str, str]:
    """Point the container CLI at the module's kubeconfig, never at ~/.kube/config."""
    return {"KUBECONFIG": spec["kubeconfig"]}


def find_cluster(name: str) -> dict[str, Any] | None:
    """The cluster entry from `container cluster list`, or None when it is not listed.

    A CLI that fails or prints something unreadable is an error, not an empty list: callers
    delete and recreate clusters on a None.
    """
    result = cli("cluster", "list", "--format", "json", check=False, quiet=True)
    if result.returncode != 0:
        raise DriverError(
            "container cluster list failed: "
            f"{(result.stderr.strip() or result.stdout.strip())[-300:]}"
        )
    try:
        entries = json.loads(result.stdout)
    except json.JSONDecodeError as err:
        raise DriverError(
            f"container cluster list printed invalid JSON: {err}"
        ) from err
    if not isinstance(entries, list):
        raise DriverError("container cluster list did not print a list")
    if not all(isinstance(e, dict) and isinstance(e.get("id"), str) for e in entries):
        # An entry we cannot read could be the cluster itself: do not treat it as absent.
        raise DriverError("container cluster list has an entry without an id")
    return next(
        (
            entry
            for entry in entries
            if isinstance(entry, dict) and entry.get("id") == name
        ),
        None,
    )


def current_context(kubeconfig: str) -> str:
    """`current-context` of a kubeconfig, read as text (the driver has no YAML parser)."""
    try:
        text = Path(kubeconfig).read_text()
    except OSError as err:
        raise DriverError(f"cannot read {kubeconfig}: {err}") from err
    for line in text.splitlines():
        if line.startswith("current-context:"):
            return line.split(":", 1)[1].strip().strip("\"'")
    raise DriverError(f"{kubeconfig} has no current-context")


def cluster_info(name: str, kubeconfig: str = "") -> dict[str, str]:
    """API endpoint, the gateway of the control-plane node's network and the kubectl context."""
    entry = find_cluster(name)
    if entry is None:
        raise DriverError(f"cluster {name} not found")
    addresses = [
        address.split("/")[0]
        for node in (entry.get("status") or {}).get("nodes", [])
        for address in node.get("addresses", [])
    ]
    gateway = ""
    result = cli("network", "ls", "--format", "json", check=False, quiet=True)
    if result.returncode != 0:
        raise DriverError(
            f"container network ls failed: {result.stderr.strip()[-300:]}"
        )
    try:
        networks = json.loads(result.stdout or "[]")
    except json.JSONDecodeError as err:
        raise DriverError(f"container network ls printed invalid JSON: {err}") from err
    if not isinstance(networks, list):
        raise DriverError("container network ls did not print a list")
    for network in networks:
        if not isinstance(network, dict):
            continue
        status = network.get("status") or {}
        subnet = status.get("ipv4Subnet")
        if subnet and addresses:
            try:
                inside = ipaddress.ip_address(addresses[0]) in ipaddress.ip_network(
                    subnet
                )
            except ValueError as err:
                raise DriverError(f"unreadable address or subnet: {err}") from err
            if inside:
                gateway = status.get("ipv4Gateway", "")
    fqdn = (entry.get("configuration") or {}).get("fqdn") or name
    return {
        "endpoint": f"https://{fqdn}:6443",
        "gateway": gateway,
        "context": current_context(kubeconfig) if kubeconfig else name,
    }


def set_current_context(kubeconfig: str, context: str) -> None:
    """Make `context` the `current-context` of a kubeconfig, edited as text.

    `container cluster write-config` can leave it unset, and kubectl then asks localhost.
    """
    path = Path(kubeconfig)
    try:
        lines = path.read_text().splitlines()
        kept = [line for line in lines if not line.startswith("current-context:")]
        path.write_text("\n".join([*kept, f"current-context: {context}"]) + "\n")
    except OSError as err:
        raise DriverError(f"cannot set the context of {kubeconfig}: {err}") from err


def write_config(spec: dict[str, Any]) -> None:
    """Write the kubeconfig of a running cluster, readable by this user only."""
    config = Path(spec["kubeconfig"])
    if config.exists():
        # umask only restricts new files: tighten a file left with looser modes before the
        # CLI writes credentials into it.
        config.chmod(0o600)
    previous = os.umask(0o077)  # the kubeconfig holds client credentials
    try:
        cli(
            "cluster",
            "write-config",
            "--name",
            spec["name"],
            "--kubeconfig",
            str(config),
            env=kubeconfig_env(spec),
        )
    finally:
        os.umask(previous)
    config.chmod(0o600)
    # The context the CLI writes is named like the cluster.
    set_current_context(str(config), spec["name"])


def ensure_cluster(spec: dict[str, Any]) -> None:
    """Create the cluster when missing or stopped; keep a running or degraded one as it is."""
    config = Path(spec["kubeconfig"])
    config.parent.mkdir(parents=True, exist_ok=True)
    had_config = config.exists()
    existing = find_cluster(spec["name"])  # raises when it cannot tell
    state = (existing.get("status") or {}).get("state") if existing else None
    if state in ("running", "degraded"):
        if state == "degraded":
            LOG.warning(
                "cluster %s is degraded: some nodes are not running; it is kept as it is",
                spec["name"],
            )
        # Written every time: a file left by another cluster of the same path or name would
        # otherwise point kubectl at the wrong API server.
        write_config(spec)
        return
    if existing is not None:
        if state != "stopped":
            raise DriverError(
                f"cluster {spec['name']} is in an unknown state {state!r}: not replacing it"
            )
        # The CLI has no `cluster start`, so a stopped cluster is replaced and its state is lost.
        LOG.warning(
            "cluster %s is stopped: deleting it and creating a new one", spec["name"]
        )
        cli("cluster", "delete", "--name", spec["name"], env=kubeconfig_env(spec))
    # From here on the cluster is ours: either it did not exist or it was just deleted.
    if config.exists():
        # umask only restricts new files, and the CLI writes credentials into this one.
        config.chmod(0o600)
    previous = os.umask(0o077)  # the kubeconfig holds client credentials
    try:
        result = cli(*cluster_args(spec), env=kubeconfig_env(spec), check=False)
    finally:
        os.umask(previous)
    if result.returncode != 0:
        LOG.error("cluster create failed: %s", result.stderr.strip()[-600:])
        # Terraform skips destroy provisioners when creation failed.
        if not os.environ.get("CONTAINER_DRIVER_KEEP"):
            try:
                # A kubeconfig that was there before this run is not ours to delete.
                destroy_cluster(spec, remove_config=not had_config)
            except DriverError as err:
                LOG.error("cleanup skipped: %s", err)
        raise SystemExit(result.returncode)
    config.chmod(0o600)


def destroy_cluster(spec: dict[str, Any], remove_config: bool = True) -> None:
    """Delete the cluster and, unless told not to, its kubeconfig; a cluster that is not listed is fine."""
    if find_cluster(spec["name"]) is not None:
        cli("cluster", "delete", "--name", spec["name"], env=kubeconfig_env(spec))
    if remove_config:
        Path(spec["kubeconfig"]).unlink(missing_ok=True)


AUDIT_MOUNTS = [
    f"    - mountPath: {AUDIT_POLICY_DIR}",
    "      name: audit-policies",
    "      readOnly: true",
    f"    - mountPath: {AUDIT_LOG_DIR}",
    "      name: audit-logs",
]
AUDIT_VOLUMES = [
    "  - hostPath:",
    f"      path: {AUDIT_POLICY_DIR}",
    "      type: DirectoryOrCreate",
    "    name: audit-policies",
    "  - hostPath:",
    f"      path: {AUDIT_LOG_DIR}",
    "      type: DirectoryOrCreate",
    "    name: audit-logs",
]
# Flags the module manages: one the spec no longer asks for is removed again.
# Seconds the manifest stays away, longer than the kubelet's 20 s file check, so it sees the removal.
STATIC_POD_PAUSE = 30
# Node annotation that lists the label keys this module manages.
LABELS_ANNOTATION = "devbox.local/managed-labels"
# Rotation limits of the audit log, the same as on the kind engine: it lives on the node's disk.
AUDIT_ROTATION = (
    ("audit-log-maxage", "7"),
    ("audit-log-maxbackup", "3"),
    ("audit-log-maxsize", "100"),
)
MANAGED_FLAGS = (
    "audit-log-path",
    "audit-policy-file",
    *(key for key, _ in AUDIT_ROTATION),
    "service-node-port-range",
)


def drop_block(lines: list[str], block: list[str]) -> list[str]:
    """`lines` without the first run that equals `block`."""
    size = len(block)
    for index in range(len(lines) - size + 1):
        if lines[index : index + size] == block:
            return lines[:index] + lines[index + size :]
    return lines


def patch_apiserver_manifest(
    text: str, flags: list[tuple[str, str]], audit: bool
) -> str:
    """Make a kubeadm static pod manifest carry exactly the module's flags and audit mounts.

    The edit is line based, anchored on the `- kube-apiserver` command entry, so it never
    depends on the node's addresses or interface names. A managed flag with another value
    is replaced, one the spec no longer asks for is removed, and the audit mounts follow
    `audit`. A manifest without an anchor the edit needs is an error: silently inserting
    nothing would leave the API server half configured.
    """
    wanted = dict(flags)
    lines = text.splitlines()
    if (wanted or audit) and "    - kube-apiserver" not in lines:
        raise DriverError(
            "the API server manifest has no '- kube-apiserver' command entry"
        )
    managed = tuple(f"- --{key}=" for key in MANAGED_FLAGS)
    lines = [line for line in lines if not line.strip().startswith(managed)]
    has_mounts = "name: audit-policies" in text
    if has_mounts and not audit:
        lines = drop_block(drop_block(lines, AUDIT_MOUNTS), AUDIT_VOLUMES)
    out: list[str] = []
    for line in lines:
        out.append(line)
        if line == "    - kube-apiserver":
            out += [f"    - --{key}={value}" for key, value in flags]
        if audit and not has_mounts:
            if line == "    volumeMounts:":
                out += AUDIT_MOUNTS
            if line == "  volumes:":
                out += AUDIT_VOLUMES
    patched = "\n".join(out) + "\n"
    if audit:
        for anchor in ("    volumeMounts:", "  volumes:"):
            if anchor not in lines:
                raise DriverError(
                    f"the API server manifest has no '{anchor.strip()}' section"
                )
        if (
            patched.count("name: audit-policies") != 2
            or patched.count("name: audit-logs") != 2
        ):
            raise DriverError(
                "the audit mounts did not land in the API server manifest"
            )
    for key, value in flags:
        if patched.count(f"    - --{key}={value}\n") != 1:
            raise DriverError(
                f"the flag --{key} did not land in the API server manifest"
            )
    return patched


def apiserver_flags(spec: dict[str, Any]) -> list[tuple[str, str]]:
    """Flags the spec asks for, in a stable order."""
    flags: list[tuple[str, str]] = []
    if spec.get("audit_policy"):
        flags += [
            ("audit-log-path", f"{AUDIT_LOG_DIR}/kube-apiserver-audit.log"),
            ("audit-policy-file", AUDIT_POLICY_PATH),
            *AUDIT_ROTATION,
        ]
    if spec.get("service_node_port_range"):
        flags.append(("service-node-port-range", spec["service_node_port_range"]))
    return flags


def node_exec(
    spec: dict[str, Any], *command: str, stdin: str | None = None, check: bool = True
) -> subprocess.CompletedProcess[str]:
    """Run a command in the control-plane node (named like the cluster)."""
    args = ["exec", *(["-i"] if stdin is not None else []), spec["name"], *command]
    return cli(*args, stdin=stdin, check=check, quiet=True)


def kubectl(spec: dict[str, Any], *args: str) -> subprocess.CompletedProcess[str]:
    """Run kubectl against the module's kubeconfig."""
    try:
        return subprocess.run(
            ["kubectl", "--kubeconfig", spec["kubeconfig"], *args],
            capture_output=True,
            text=True,
            check=False,
        )  # nosec B603 B607 - argument list, no shell
    except FileNotFoundError as err:
        raise DriverError("kubectl is not on PATH") from err


def api_ready(spec: dict[str, Any]) -> bool:
    return kubectl(spec, "get", "--raw", "/readyz").returncode == 0


def live_apiserver_command(spec: dict[str, Any]) -> list[str] | None:
    """Command line of the running API server, from its mirror pod; None until it answers."""
    result = kubectl(
        spec,
        "-n",
        "kube-system",
        "get",
        "pod",
        f"kube-apiserver-{spec['name']}",
        "-o",
        "json",
    )
    if result.returncode != 0:
        return None
    try:
        pod = json.loads(result.stdout)
        command = pod["spec"]["containers"][0]["command"]
    except (json.JSONDecodeError, KeyError, IndexError, TypeError):
        return None
    return command if isinstance(command, list) else None


def flags_are_live(command: list[str], flags: list[tuple[str, str]]) -> bool:
    """The managed flags in `command` are exactly `flags`."""
    present = {
        entry[2:].split("=", 1)[0]: entry.split("=", 1)[1]
        for entry in command
        if entry.startswith("--") and "=" in entry
    }
    managed = {key: present[key] for key in MANAGED_FLAGS if key in present}
    return managed == dict(flags)


def wait_api_restart(
    spec: dict[str, Any], flags: list[tuple[str, str]], timeout: float = 240.0
) -> None:
    """Wait until the API server answers and runs with the patched flags."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if api_ready(spec):
            command = live_apiserver_command(spec)
            if command is not None and flags_are_live(command, flags):
                return
        time.sleep(3)
    raise DriverError(
        f"the API server did not come back with the new flags within {timeout:.0f}s"
    )


def patch_node_apiserver(spec: dict[str, Any]) -> None:
    """Write the audit policy and patch the API server manifest, once."""
    policy_changed = False
    if spec.get("audit_policy"):
        policy = Path(spec["audit_policy"]).read_text()
        before = node_exec(spec, "cat", AUDIT_POLICY_PATH, check=False)
        policy_changed = before.returncode != 0 or before.stdout != policy
        node_exec(
            spec,
            "sh",
            "-c",
            f"mkdir -p {AUDIT_POLICY_DIR} {AUDIT_LOG_DIR} && cat > {AUDIT_POLICY_PATH}",
            stdin=policy,
        )
    current = node_exec(spec, "cat", APISERVER_MANIFEST).stdout
    if not current.strip():
        raise DriverError(f"{APISERVER_MANIFEST} is empty or unreadable")
    patched = patch_apiserver_manifest(
        current, apiserver_flags(spec), bool(spec.get("audit_policy"))
    )
    if patched == current:
        if (
            not policy_changed
            and not apiserver_flags(spec)
            and not spec.get("audit_policy")
        ):
            return  # nothing was ever configured here, so there is nothing to verify (and no kubectl needed)
        if policy_changed:
            # The API server reads the policy file only at start, and the manifest did not change,
            # so take the static pod away and bring it back to make the kubelet start it again.
            LOG.info("audit policy changed: restarting the API server")
            node_exec(
                spec,
                "sh",
                "-c",
                # The trap puts the manifest back on any exit, so an interrupted run or a failed
                # step cannot leave the node without its API server.
                "off=/etc/kubernetes/kube-apiserver.yaml.off; "
                f'restore() {{ [ ! -e "$off" ] || mv "$off" {APISERVER_MANIFEST}; }}; '
                "trap restore EXIT HUP INT TERM; "
                f'mv {APISERVER_MANIFEST} "$off" && sleep {STATIC_POD_PAUSE}',
            )
        wait_api_restart(spec, apiserver_flags(spec))
        return
    # Written outside the manifests directory, then moved in: the kubelet never sees a partial file.
    node_exec(
        spec,
        "sh",
        "-c",
        f"cat > /etc/kubernetes/kube-apiserver.yaml.new && mv /etc/kubernetes/kube-apiserver.yaml.new {APISERVER_MANIFEST}",
        stdin=patched,
    )
    wait_api_restart(spec, apiserver_flags(spec))


def first_upstream(resolv_conf: str) -> str:
    """First non-loopback nameserver of a resolv.conf, or an empty string."""
    for line in resolv_conf.splitlines():
        fields = line.split()
        if len(fields) >= 2 and fields[0] == "nameserver":
            try:
                # An IPv6 address may carry a zone, as in fe80::1%eth0.
                address = ipaddress.ip_address(fields[1].split("%")[0])
            except ValueError:
                continue
            if not address.is_loopback:
                return fields[1]
    return ""


def prefer_local_resolver(resolv_conf: str) -> str:
    """Put dnsmasq (127.0.0.1) first in a resolv.conf, once."""
    # Any existing loopback entry is dropped first: left in a later position it would let
    # lookups reach an upstream before dnsmasq.
    lines = [
        line
        for line in resolv_conf.splitlines()
        if line.split()[:2] != ["nameserver", "127.0.0.1"]
    ]
    return "\n".join(["nameserver 127.0.0.1", *lines]) + "\n"


def patch_node_dnsmasq(spec: dict[str, Any]) -> None:
    """Install dnsmasq in the node, run the module's script and make the node use it.

    The node has no systemd-resolved, so nothing routes the domain to dnsmasq by itself:
    the upstream is read first (dnsmasq must not forward to itself), then /etc/resolv.conf
    lists dnsmasq first, which the script's final check needs.
    """
    dns = spec["dnsmasq"]
    node_exec(
        spec,
        "bash",
        "-c",
        "command -v dnsmasq >/dev/null || (apt-get update -qq && "
        "DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq)",
    )
    iface = node_exec(
        spec, "sh", "-c", "ip route show default | awk '{print $5; exit}'"
    ).stdout.strip()
    resolv_conf = node_exec(spec, "cat", "/etc/resolv.conf").stdout
    upstream = dns.get("upstream") or first_upstream(resolv_conf)
    if not upstream:
        # Rewriting resolv.conf first would make dnsmasq forward to itself.
        raise DriverError(
            "dnsmasq has no upstream: the node lists no non-loopback nameserver; set dnsmasq_upstream"
        )
    environment = [f"DOMAIN_NAME={dns['domain']}", f"IFACE={iface or 'eth0'}"]
    if upstream:
        environment.append(f"UPSTREAM_DNS={upstream}")
    script = Path(dns["script"]).read_text()
    write = ("sh", "-c", "cat > /etc/resolv.conf")
    node_exec(spec, *write, stdin=prefer_local_resolver(resolv_conf))
    try:
        node_exec(spec, "env", *environment, "bash", "-s", stdin=script)
    except BaseException:
        # Also on SystemExit and Ctrl-C: the node must not be left resolving through a
        # dnsmasq that did not start.
        node_exec(spec, *write, stdin=resolv_conf, check=False)
        raise


def label_node(spec: dict[str, Any]) -> None:
    """Label the control-plane node, once the API answers."""
    for _ in range(60):
        if api_ready(spec):
            break
        time.sleep(3)
    else:
        raise DriverError(
            "the API server did not answer, so the node cannot be labelled"
        )
    wanted = spec.get("labels") or {}
    # The keys this module set earlier live in an annotation, so a label dropped from the spec
    # is removed from the node too.
    node = kubectl(spec, "get", "node", spec["name"], "-o", "json")
    previous: set[str] = set()
    if node.returncode == 0:
        try:
            annotations = json.loads(node.stdout)["metadata"].get("annotations") or {}
            previous = {
                k for k in annotations.get(LABELS_ANNOTATION, "").split(",") if k
            }
        except (json.JSONDecodeError, KeyError, TypeError):
            previous = set()
    stale = sorted(previous - set(wanted))
    if stale:
        result = kubectl(
            spec, "label", "node", spec["name"], *[f"{key}-" for key in stale]
        )
        if result.returncode != 0:
            LOG.error("removing labels failed: %s", result.stderr.strip())
            raise SystemExit(result.returncode)
    pairs = [f"{key}={value}" for key, value in sorted(wanted.items())]
    if pairs:
        result = kubectl(spec, "label", "node", spec["name"], *pairs, "--overwrite")
        if result.returncode != 0:
            LOG.error("labelling failed: %s", result.stderr.strip())
            raise SystemExit(result.returncode)
    if previous or wanted:
        value = ",".join(sorted(wanted))
        result = kubectl(
            spec,
            "annotate",
            "node",
            spec["name"],
            f"{LABELS_ANNOTATION}={value}",
            "--overwrite",
        )
        if result.returncode != 0:
            # Without the record, a later label removal would not be noticed.
            LOG.error("recording the managed labels failed: %s", result.stderr.strip())
            raise SystemExit(result.returncode)


def ensure_node(spec: dict[str, Any]) -> None:
    """Apply the node settings the cluster command has no flag for.

    A node that cannot be reached is an error, even with nothing requested: a setting may have
    just been removed, and succeeding would leave it on the node with no retry.
    """
    if node_exec(spec, "true", check=False).returncode != 0:
        raise DriverError(f"cannot exec into node {spec['name']}")
    # Also takes flags and audit mounts out again when the spec no longer asks for them.
    patch_node_apiserver(spec)
    if spec.get("dnsmasq"):
        patch_node_dnsmasq(spec)
    if spec.get("labels"):
        if not shutil.which("kubectl"):
            raise DriverError("node labels need kubectl on PATH")
        label_node(spec)
    elif spec.get("kubeconfig") and shutil.which("kubectl") and api_ready(spec):
        # No labels wanted: take off any this module set before.
        label_node(spec)


def build_parser() -> argparse.ArgumentParser:
    """Command line: `up|down KIND`, and `info cluster` for a Terraform external data source."""
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("action", choices=["up", "down", "info"])
    parser.add_argument(
        "kind", choices=["container", "network", "volume", "image", "cluster", "node"]
    )
    parser.add_argument(
        "--spec-env", default="SPEC", help="environment variable holding the JSON spec"
    )
    parser.add_argument("--debug", action="store_true")
    return parser


def main(argv: list[str] | None = None) -> int:
    """Entry point."""
    args = build_parser().parse_args(argv)
    logging.basicConfig(
        level=logging.DEBUG if args.debug else logging.INFO,
        format="%(message)s",
        stream=sys.stderr,
    )
    # Terraform hides provisioner output when the config holds a sensitive value, so keep
    # the driver's messages (never the spec) in a log file as well.
    log_file = Path(
        os.environ.get(
            "CONTAINER_DRIVER_LOG", Path(tempfile.gettempdir()) / "container-driver.log"
        )
    )
    # Created private: it can hold the last lines of a failed container's output.
    os.close(os.open(log_file, os.O_CREAT | os.O_WRONLY | os.O_APPEND, 0o600))
    handler = logging.FileHandler(log_file)
    handler.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
    LOG.addHandler(handler)
    try:
        return run(args)
    except DriverError as err:
        LOG.error("%s", err)
        return 1


def run(args: argparse.Namespace) -> int:
    """Run the parsed action."""
    if args.action == "info":
        # Terraform's external protocol: a JSON query on stdin, a flat JSON object of strings out.
        query = json.load(sys.stdin)
        json.dump(cluster_info(query["name"], query.get("kubeconfig", "")), sys.stdout)
        return 0
    spec = json.loads(os.environ[args.spec_env])
    if args.action == "down":
        destroy(args.kind, spec)
        return 0
    {
        "container": ensure_container,
        "network": ensure_network,
        "volume": ensure_volume,
        "image": ensure_image,
        "cluster": ensure_cluster,
        "node": ensure_node,
    }[args.kind](spec)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
