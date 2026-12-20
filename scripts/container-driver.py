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
import hashlib
import json
import logging
import os
import subprocess  # nosec B404 - the driver's whole job is running the container CLI
import sys
import tempfile
import time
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
    """Tag of the image that carries the uploads of a container."""
    return f"tf-{name}:{spec_hash(spec['uploads'])}"


def dockerfile(base: str, uploads: list[dict[str, Any]]) -> str:
    """Dockerfile that copies every upload over `base`; works for distroless images."""
    lines = [f"FROM {base}"]
    for index, upload in enumerate(uploads):
        owner = f" --chown={upload['uid']}:{upload['gid']}" if "uid" in upload else ""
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


def run_args(spec: dict[str, Any], image: str, detach: bool) -> list[str]:
    """Arguments for `container run` (after the executable name)."""
    args = ["run", "--name", spec["name"], "-l", f"{HASH_LABEL}={spec['hash']}"]
    args += ["-d"] if detach else ["--rm"]
    if spec.get("platform"):
        args += ["--platform", spec["platform"]]
        if spec["platform"].endswith("amd64"):
            args += ["--rosetta"]
    if spec.get("user"):
        args += ["-u", spec["user"]]
    for key, value in sorted(spec.get("env", {}).items()):
        args += ["-e", f"{key}={value}"]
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
        host = f"{port['ip']}:" if port.get("ip") else ""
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


def parse_duration(value: str | None, default: float) -> float:
    """Seconds from a Go-style duration such as `30s`, `1m30s` or `500ms`."""
    if not value:
        return default
    total, number = 0.0, ""
    units = {"ms": 0.001, "s": 1.0, "m": 60.0, "h": 3600.0}
    index = 0
    while index < len(value):
        char = value[index]
        if char.isdigit() or char == ".":
            number += char
            index += 1
            continue
        unit = "ms" if value.startswith("ms", index) else char
        total += float(number) * units[unit]
        number = ""
        index += len(unit)
    return total


def cli(
    *args: str, check: bool = True, quiet: bool = False
) -> subprocess.CompletedProcess[str]:
    """Run the container CLI with an argument list."""
    LOG.debug("%s %s", CLI, " ".join(args))
    result = subprocess.run(
        [CLI, *args], capture_output=True, text=True, check=False
    )  # nosec B603 - argument list, no shell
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


def inspect(kind: str, name: str) -> dict[str, Any] | None:
    """First inspect entry, or None when the object is missing."""
    command = ["inspect", name] if kind == "container" else [kind, "inspect", name]
    result = cli(*command, check=False, quiet=True)
    if result.returncode != 0:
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
    """Create the volume when missing and hand it to its owner once."""
    if inspect("volume", spec["name"]) is not None:
        return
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
    target.parent.mkdir(parents=True, exist_ok=True)
    for directory in [target.parent, *target.parent.parents]:
        if tree in (directory, *directory.parents):
            directory.chmod(0o755)
    target.write_bytes(base64.b64decode(upload["content_b64"]))
    target.chmod(int(upload.get("mode") or "0644", 8))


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
    return tag


def wait_healthy(spec: dict[str, Any]) -> None:
    """Emulate a Docker healthcheck by polling `container exec`."""
    health = spec.get("healthcheck")
    command = health_command(health["test"]) if health else []
    if not command:
        return
    interval = parse_duration(health.get("interval"), 30.0)
    timeout = parse_duration(spec.get("wait_timeout"), 300.0)
    retries = int(health.get("retries") or 3)
    time.sleep(parse_duration(health.get("start_period"), 0.0))
    deadline, failures = time.monotonic() + timeout, 0
    while time.monotonic() < deadline:
        if cli("exec", spec["name"], *command, check=False, quiet=True).returncode == 0:
            return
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
    cli("stop", name, check=False, quiet=True)
    cli("delete", name, check=False, quiet=True)


def ensure_container(spec: dict[str, Any]) -> None:
    """Converge a long-running container, or run a one-shot to completion."""
    spec["hash"] = spec_hash(
        {key: value for key, value in spec.items() if key != "hash"}
    )
    image = build_derived_image(spec) if spec.get("uploads") else spec["image"]
    if not spec.get("must_run", True):
        remove_container(spec["name"])
        result = cli(*run_args(spec, image, detach=False), check=False)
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
    cli(*run_args(spec, image, detach=True))
    wait_or_clean_up(spec)


def destroy(kind: str, spec: dict[str, Any]) -> None:
    """Remove the object; a missing object is fine."""
    if kind == "container":
        remove_container(spec["name"])
        if spec.get("uploads"):
            cli(
                "image",
                "delete",
                derived_image_tag(spec["name"], spec),
                check=False,
                quiet=True,
            )
    elif kind == "network":
        cli("network", "delete", spec["name"], check=False, quiet=True)
    elif kind == "volume":
        cli("volume", "delete", spec["name"], check=False, quiet=True)
    elif kind == "image" and not spec.get("keep_locally"):
        cli("image", "delete", spec["name"], check=False, quiet=True)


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
