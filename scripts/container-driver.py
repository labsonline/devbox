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
import json
import logging
import os
import subprocess  # nosec B404 - the driver's whole job is running the container CLI
import sys
import tempfile
import time
from collections.abc import Iterator
from pathlib import Path
from typing import Any

LOG = logging.getLogger("container-driver")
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
) -> subprocess.CompletedProcess[str]:
    """Run the container CLI with an argument list.

    A command that outlives `timeout` seconds is killed and reported as failed (124).
    """
    # Secrets travel in an env file, never in arguments, so the arguments are safe to log.
    LOG.debug("%s %s", CLI, " ".join(args))
    try:
        result = subprocess.run(
            [CLI, *args], capture_output=True, text=True, check=False, timeout=timeout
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
    elif kind == "image" and not spec.get("keep_locally"):
        delete_existing("image", spec["name"])


def build_parser() -> argparse.ArgumentParser:
    """Command line: `up|down KIND`."""
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("action", choices=["up", "down"])
    parser.add_argument("kind", choices=["container", "network", "volume", "image"])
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
    spec = json.loads(os.environ[args.spec_env])
    if args.action == "down":
        destroy(args.kind, spec)
        return 0
    {
        "container": ensure_container,
        "network": ensure_network,
        "volume": ensure_volume,
        "image": ensure_image,
    }[args.kind](spec)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
