#!/usr/bin/env -S uv run --script
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
"""Issue the ML-DSA CA chain and leaf certificates described in the module README.

ML-DSA-87 signs the root and intermediate CAs, ML-DSA-65 the leaves. Reruns are
safe: an existing CA key is never overwritten, and a certificate is reissued only
when it is missing, about to expire, or its definition changed.

Environment:
    OUTPUT   directory that receives the PEM files
    NAME     organisation name, also used in the CA common names
    LEAVES   JSON object: name -> {common_name, usage, dns_names, ip_addresses}
    EXTERNAL_ROOT  optional; non-empty means the root lives elsewhere: write
                   intermediate.csr and issue leaves once CHAIN is given
    CHAIN    optional, with EXTERNAL_ROOT: the signed intermediate, then the root
    ISSUER   optional directory of another intermediate CA: issue only leaves,
             signed by it
    ROOT_DIR optional directory of another root CA: sign this intermediate with
             its key
    CSRS     optional JSON object: name -> CA signing request for the root to sign
    OPENSSL  optional path to OpenSSL 3.5 or later (default: openssl)
"""

import contextlib
import fcntl
import hashlib
import ipaddress
import json
import logging
import os
import re
import shutil
import ssl

# Needed to drive the openssl CLI; calls pass an argument list, never a shell.
import subprocess  # nosec B404
import tempfile
import time
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

LOG = logging.getLogger("mldsa")

ROOT_CERT = "ca.pem"

DAY = 86400
ROOT_DAYS = 1825
INTERMEDIATE_DAYS = 730
LEAF_DAYS = 361
LEAF_RENEW_DAYS = 30
# The intermediate is renewed while it still outlives any leaf issued from it.
INTERMEDIATE_RENEW_DAYS = LEAF_DAYS + 1

RESERVED = {"ca", "ca-bundle", "intermediate", "intermediate-full", "root"}
CERTIFICATE = re.compile(
    r"-----BEGIN CERTIFICATE-----[^-]+-----END CERTIFICATE-----"
)
USAGES = {"server": "serverAuth", "client": "clientAuth"}
# Store private keys as the 32-byte seed, the only ML-DSA form Go reads.
SEED_ONLY = ["-provparam", "ml-dsa.output_formats=seed-only"]


class PkiError(Exception):
    """A problem the operator has to resolve."""


class OpenSslError(PkiError):
    """An openssl invocation that exited non-zero."""

    def __init__(self, message: str, returncode: int) -> None:
        super().__init__(message)
        self.returncode = returncode


# `openssl verify` exits with 2 when the certificate does not verify; any other
# failure (a broken configuration, a missing file) is not a verdict.
VERIFY_FAILED = 2


@dataclass(frozen=True)
class Leaf:
    name: str
    common_name: str
    usage: str
    san: str


def parse_leaves(raw: str) -> list[Leaf]:
    """Validate the LEAVES JSON before anything is written."""
    try:
        items = json.loads(raw).items()
    except (json.JSONDecodeError, AttributeError) as error:
        raise PkiError(f"LEAVES must be a JSON object: {error}") from error

    parsed = [parse_leaf(name, spec) for name, spec in sorted(items)]
    # Filesystems such as macOS APFS ignore case, so "Web" and "web" collide.
    names: dict[str, str] = {}
    for leaf in parsed:
        other = names.setdefault(leaf.name.lower(), leaf.name)
        if other != leaf.name:
            raise PkiError(
                f"leaf names {other!r} and {leaf.name!r} differ only by case"
            )
    return parsed


def parse_leaf(name: str, spec: object) -> Leaf:
    # Compare in lower case: on a case-insensitive filesystem "CA" is ca.pem.
    folded = name.lower()
    if (
        not re.fullmatch(r"[A-Za-z0-9_-]+", name)
        or folded in RESERVED
        or folded.endswith("-key")
    ):
        raise PkiError(f"leaf name {name!r} is reserved or not a safe file name")
    if not isinstance(spec, dict):
        raise PkiError(f"{name}: the definition must be a JSON object")
    usage = spec.get("usage")
    if not isinstance(usage, str) or usage not in USAGES:
        raise PkiError(f"{name}: usage must be server or client")
    common_name = spec.get("common_name")
    if not isinstance(common_name, str) or not common_name:
        raise PkiError(f"{name}: common_name is required and must be a string")

    dns_names = spec.get("dns_names") or []
    if not isinstance(dns_names, list) or not all(
        isinstance(d, str) for d in dns_names
    ):
        raise PkiError(f"{name}: dns_names must be a list of strings")
    for dns in dns_names:
        # A comma or newline would add entries to the OpenSSL extension file.
        if not re.fullmatch(r"[A-Za-z0-9*._-]+", dns):
            raise PkiError(f"{name}: invalid DNS name {dns!r}")
    ips = spec.get("ip_addresses") or []
    if not isinstance(ips, list) or not all(isinstance(ip, str) for ip in ips):
        raise PkiError(f"{name}: ip_addresses must be a list of strings")
    for ip in ips:
        # A zone ID such as "fe80::1%eth0" parses but is not valid in a SAN.
        if "%" in str(ip):
            raise PkiError(f"{name}: IPv6 zone IDs are not allowed: {ip!r}")
    try:
        addresses = [str(ipaddress.ip_address(ip)) for ip in ips]
    except ValueError as error:
        raise PkiError(f"{name}: invalid IP address: {error}") from error
    if usage == "server" and not dns_names and not addresses:
        raise PkiError(f"{name}: a server leaf needs a DNS name or an IP address")

    san = ",".join([f"DNS:{d}" for d in dns_names] + [f"IP:{a}" for a in addresses])
    return Leaf(name, common_name, USAGES[usage], san)


def parse_requests(raw: str, leaves: list[Leaf]) -> dict[str, str]:
    """Validate the CSRS JSON: names become file names beside the leaves."""
    try:
        items = sorted(json.loads(raw).items())
    except (json.JSONDecodeError, AttributeError) as error:
        raise PkiError(f"CSRS must be a JSON object: {error}") from error

    taken = {leaf.name.lower() for leaf in leaves} | RESERVED
    for name, request in items:
        folded = name.lower()
        files = {folded, f"{folded}-chain"}
        if (
            not re.fullmatch(r"[A-Za-z0-9_-]+", name)
            or folded.endswith(("-key", "-chain"))
            or files & taken
        ):
            raise PkiError(f"CSR name {name!r} is reserved, taken or not a safe name")
        if not isinstance(request, str):
            raise PkiError(f"{name}: the signing request must be a PEM string")
        taken |= files
    return dict(items)


def subject(organisation: str, common_name: str) -> str:
    fields = {
        "C": "CA",
        "ST": "ON",
        "L": "Toronto",
        "O": organisation,
        "OU": "Certificate Authority",
        "CN": common_name,
    }
    # "/" separates fields and "+" joins them, so both need escaping in values.
    return "".join(
        f"/{key}={re.sub(r'([/+\\])', r'\\\1', value)}" for key, value in fields.items()
    )


class Pki:
    def __init__(self, output: Path, openssl: str = "openssl") -> None:
        self.output = output
        self.openssl = openssl
        # Where the intermediate that signs leaves lives.
        self.ca_dir = output

    def run(
        self,
        organisation: str,
        leaves: list[Leaf],
        *,
        external_root: bool = False,
        chain: str = "",
        requests: dict[str, str] | None = None,
        issuer: Path | None = None,
        root_dir: Path | None = None,
    ) -> None:
        if root_dir and (external_root or issuer or requests):
            raise PkiError("a root directory excludes the other modes and CA requests")
        if issuer and (external_root or requests):
            raise PkiError("an issuer excludes an external root and CA requests")
        if external_root and requests:
            raise PkiError("a CA with an external root cannot sign requests")
        self.check_version()
        self.output.mkdir(mode=0o700, parents=True, exist_ok=True)
        # mkdir applies the mode only to a directory it creates; the keys live here.
        self.output.chmod(0o700)
        # Keep the private keys out of git, wherever this is run from.
        (self.output / ".gitignore").write_text("*\n")

        intermediate = subject(organisation, f"{organisation} Intermediate CA")
        with self.locked():
            if issuer:
                self.use_issuer(issuer)
            elif external_root:
                if not self.ensure_external(intermediate, chain):
                    return
            elif root_dir:
                self.use_root(root_dir)
                self.ensure_intermediate(intermediate, root_dir / "ca-key.pem")
            else:
                self.ensure_root(subject(organisation, f"{organisation} Root CA"))
                self.ensure_intermediate(intermediate)
                for name, request in (requests or {}).items():
                    self.ensure_signed(name, request)
            for leaf in leaves:
                self.ensure_leaf(organisation, leaf)

        # Another instance may issue this CA's leaves into the same directory.
        if (external_root or root_dir) and not leaves:
            return

        stale = {p.name.removesuffix("-key.pem") for p in self.output.glob("*-key.pem")}
        for name in sorted(stale - RESERVED - {leaf.name for leaf in leaves}):
            LOG.warning("%s is no longer a leaf; its files are left in place", name)

    @contextlib.contextmanager
    def locked(self) -> Iterator[None]:
        """Hold an exclusive lock on the output directory, so two runs cannot both create a CA key."""
        with open(self.output / ".lock", "a", encoding="utf-8") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(handle, fcntl.LOCK_UN)

    def ssl(self, *args: str) -> str:
        try:
            # The binary is the operator's choice and no argument reaches a shell.
            result = subprocess.run(  # nosec B603
                [self.openssl, *args], check=True, capture_output=True, text=True
            )
        except FileNotFoundError as error:
            raise PkiError(f"{self.openssl} not found") from error
        except subprocess.CalledProcessError as error:
            raise OpenSslError(
                f"openssl {args[0]} failed: {error.stderr.strip()}", error.returncode
            ) from error
        return result.stdout

    def check_version(self) -> None:
        version = self.ssl("version")
        match = re.match(r"OpenSSL (\d+)\.(\d+)", version)
        if not match or (int(match[1]), int(match[2])) < (3, 5):
            raise PkiError(f"OpenSSL 3.5 or later is required, found {version.strip()}")

    def days_left(self, cert: Path) -> int:
        end = self.ssl("x509", "-in", str(cert), "-noout", "-enddate")
        seconds = ssl.cert_time_to_seconds(end.strip().removeprefix("notAfter="))
        return int((seconds - time.time()) // DAY)

    def verifies(self, cert: Path, *chain: str) -> bool:
        try:
            self.ssl("verify", "-x509_strict", *chain, str(cert))
        except OpenSslError as error:
            if error.returncode == VERIFY_FAILED:
                return False
            raise
        return True

    def pair_matches(self, cert: Path, key: Path) -> bool:
        """True when the certificate was issued for this private key."""
        from_cert = self.ssl("x509", "-in", str(cert), "-noout", "-pubkey")
        from_key = self.ssl("pkey", "-in", str(key), "-pubout")
        return from_cert == from_key

    def generate_key(self, algorithm: str, path: Path) -> None:
        self.ssl("genpkey", *SEED_ONLY, "-algorithm", algorithm, "-out", str(path))
        path.chmod(0o600)

    def ca_key(self, name: str) -> Path:
        """Return the CA key, creating it only for a CA that does not exist yet."""
        key = self.output / f"{name}-key.pem"
        if key.exists():
            return key
        if (self.output / f"{name}.pem").exists():
            raise PkiError(
                f"{name}.pem exists without {key.name}; restore the key, "
                f"or delete {name}.pem to replace this CA"
            )
        with tempfile.TemporaryDirectory(dir=self.output) as tmp:
            self.generate_key("ML-DSA-87", Path(tmp) / key.name)
            os.replace(Path(tmp) / key.name, key)
        return key

    def recorded(self, name: str) -> str | None:
        record = self.output / f".{name}.spec"
        return record.read_text() if record.exists() else None

    def record(self, name: str, value: str) -> None:
        (self.output / f".{name}.spec").write_text(value)

    def ensure_root(self, subj: str) -> None:
        key = self.ca_key("ca")
        cert = self.output / ROOT_CERT
        if cert.exists():
            if not self.pair_matches(cert, key):
                raise PkiError(f"{cert.name} was not issued for {key.name}")
            # Replacing the root means trusting it again everywhere, so only warn.
            recorded = self.recorded("ca")
            if recorded is None:
                # Fail closed: without the record a NAME change would go unnoticed.
                raise PkiError(
                    f"{cert.name} has no .ca.spec record of its subject; "
                    f"delete {cert.name} to reissue the root CA"
                )
            if recorded != subj:
                raise PkiError("NAME changed; delete ca.pem to reissue the root CA")
            if self.days_left(cert) < INTERMEDIATE_RENEW_DAYS:
                LOG.warning("the root CA expires within a year; plan its rotation")
            return
        LOG.info("issuing the root CA")
        self.ssl(
            "req", "-utf8", "-x509", "-new", "-key", str(key), "-days", str(ROOT_DAYS),
            "-subj", subj,
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "subjectKeyIdentifier=hash",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign",
            "-out", str(cert),
        )  # fmt: skip
        cert.chmod(
            0o644
        )  # public material: other users (Traefik, containers) must read it
        self.record("ca", subj)

    def use_root(self, root_dir: Path) -> None:
        if (self.output / "ca-key.pem").exists():
            raise PkiError(
                f"{self.output} holds a root key of its own; "
                "use another output directory"
            )
        missing = [n for n in (ROOT_CERT, "ca-key.pem") if not (root_dir / n).exists()]
        if missing:
            raise PkiError(f"{root_dir} has no {', '.join(missing)}; apply the root first")
        self.publish(self.output / ROOT_CERT, (root_dir / ROOT_CERT).read_text())

    def ensure_intermediate(self, subj: str, ca_key: Path | None = None) -> None:
        root = self.output / ROOT_CERT
        key = self.ca_key("intermediate")
        cert = self.output / "intermediate.pem"

        current = (
            cert.exists()
            and self.recorded("intermediate") in (None, subj)
            and self.pair_matches(cert, key)
            and self.verifies(cert, "-CAfile", str(root))
            and self.days_left(cert) >= INTERMEDIATE_RENEW_DAYS
        )
        if not current:
            days = min(INTERMEDIATE_DAYS, self.days_left(root) - 1)
            if days < INTERMEDIATE_RENEW_DAYS:
                raise PkiError("the root CA expires too soon; rotate it")
            LOG.info("issuing the intermediate CA for %d days", days)
            self.sign(
                key, subj, root, ca_key or self.output / "ca-key.pem", days, cert,
                [
                    "basicConstraints=critical,CA:TRUE,pathlen:0",
                    "keyUsage=critical,keyCertSign,cRLSign",
                ],
            )  # fmt: skip
            self.record("intermediate", subj)

        chain = cert.read_text() + root.read_text()
        full = self.output / "intermediate-full.pem"
        full.write_text(chain)
        full.chmod(0o644)

    def request_matches(self, request: Path, key: Path) -> bool:
        from_request = self.ssl("req", "-in", str(request), "-noout", "-pubkey")
        return from_request == self.ssl("pkey", "-in", str(key), "-pubout")

    def publish(self, path: Path, content: str) -> None:
        path.write_text(content)
        path.chmod(0o644)

    def ensure_external(self, subj: str, chain: str) -> bool:
        """Write the intermediate's signing request and install the signed chain.

        Returns False while the root has not signed the request yet.
        """
        if (self.output / "ca-key.pem").exists():
            raise PkiError(
                f"{self.output} holds a root key of its own; "
                "use another output directory for an external root"
            )
        key = self.ca_key("intermediate")
        request = self.output / "intermediate.csr"
        # Kept as it is once written: a new signature would look like a new request.
        if not (
            request.exists()
            and self.recorded("request") == subj
            and self.request_matches(request, key)
        ):
            self.ssl(
                "req", "-utf8", "-new", "-key", str(key), "-subj", subj,
                "-out", str(request),
            )  # fmt: skip
            request.chmod(0o644)
            self.record("request", subj)

        if not chain.strip():
            LOG.info("have the root sign %s, then pass the chain back", request)
            return False

        certs = CERTIFICATE.findall(chain)
        if len(certs) != 2:
            raise PkiError("CHAIN must be the signed intermediate, then the root")
        with tempfile.TemporaryDirectory(dir=self.output) as tmp:
            cert, root = Path(tmp) / "intermediate.pem", Path(tmp) / ROOT_CERT
            self.publish(cert, certs[0] + "\n")
            self.publish(root, certs[1] + "\n")
            if not self.pair_matches(cert, key):
                raise PkiError("the signed intermediate is not for this CA's key")
            if not self.verifies(cert, "-CAfile", str(root)):
                raise PkiError("the signed intermediate does not verify with the root")
            days = self.days_left(cert)
            if days < 2:
                raise PkiError("the signed intermediate has expired; have it re-signed")
            if days < INTERMEDIATE_RENEW_DAYS:
                LOG.warning("the intermediate CA expires within a year; re-sign it")
            os.replace(root, self.output / ROOT_CERT)
            os.replace(cert, self.output / cert.name)
        self.publish(self.output / "intermediate-full.pem", "\n".join(certs) + "\n")
        return True

    def ensure_signed(self, name: str, request: str) -> None:
        """Sign another CA's request with the root, as <name>.pem and a chain."""
        root = self.output / ROOT_CERT
        cert = self.output / f"{name}.pem"
        spec = hashlib.sha256(request.strip().encode()).hexdigest()

        if not (
            cert.exists()
            and self.recorded(name) == spec
            and self.verifies(cert, "-CAfile", str(root))
            and self.days_left(cert) >= INTERMEDIATE_RENEW_DAYS
        ):
            days = min(INTERMEDIATE_DAYS, self.days_left(root) - 1)
            if days < INTERMEDIATE_RENEW_DAYS:
                raise PkiError("the root CA expires too soon; rotate it")
            LOG.info("signing the CA request %s for %d days", name, days)
            with tempfile.TemporaryDirectory(dir=self.output) as tmp:
                csr = Path(tmp) / "request.csr"
                csr.write_text(request)
                self.sign_request(
                    csr, root, self.output / "ca-key.pem", days, cert,
                    [
                        "basicConstraints=critical,CA:TRUE,pathlen:0",
                        "keyUsage=critical,keyCertSign,cRLSign",
                    ],
                )  # fmt: skip
            self.record(name, spec)

        self.publish(
            self.output / f"{name}-chain.pem", cert.read_text() + root.read_text()
        )

    def use_issuer(self, issuer: Path) -> None:
        missing = [
            name
            for name in (ROOT_CERT, "intermediate.pem", "intermediate-key.pem")
            if not (issuer / name).exists()
        ]
        if missing:
            raise PkiError(f"{issuer} has no {', '.join(missing)}; apply that CA first")
        if self.days_left(issuer / "intermediate.pem") < 2:
            raise PkiError("the issuing CA has expired; have it re-signed")
        self.ca_dir = issuer

    def ensure_leaf(self, organisation: str, leaf: Leaf) -> None:
        issuer = self.ca_dir / "intermediate.pem"
        cert = self.output / f"{leaf.name}.pem"
        key = self.output / f"{leaf.name}-key.pem"
        subj = subject(organisation, leaf.common_name)
        spec = json.dumps([subj, leaf.usage, leaf.san])

        chain = ["-CAfile", str(self.ca_dir / ROOT_CERT), "-untrusted", str(issuer)]
        if (
            cert.exists()
            and key.exists()
            and self.recorded(leaf.name) == spec
            and self.pair_matches(cert, key)
            and self.verifies(cert, *chain)
            and self.days_left(cert) >= LEAF_RENEW_DAYS
        ):
            return

        LOG.info("issuing %s", leaf.name)
        extensions = [
            "basicConstraints=critical,CA:FALSE",
            "keyUsage=critical,digitalSignature",
            f"extendedKeyUsage={leaf.usage}",
        ]
        if leaf.san:
            extensions.append(f"subjectAltName={leaf.san}")

        # Build both files aside so that a failure keeps the old pair. The two
        # renames below are not one atomic step: if the second one fails the old
        # key is put back, and a crash between them leaves a key that no longer
        # matches the certificate, which pair_matches() finds on the next run and
        # reissues.
        with tempfile.TemporaryDirectory(dir=self.output) as tmp:
            new_key, new_cert = Path(tmp) / key.name, Path(tmp) / cert.name
            self.generate_key("ML-DSA-65", new_key)
            self.sign(
                new_key, subj, issuer, self.ca_dir / "intermediate-key.pem",
                min(LEAF_DAYS, self.days_left(issuer) - 1), new_cert, extensions,
            )  # fmt: skip
            backup = Path(tmp) / "previous-key.pem"
            if key.exists():
                shutil.copy2(key, backup)
            os.replace(new_key, key)
            try:
                os.replace(new_cert, cert)
            except OSError:
                if backup.exists():
                    os.replace(backup, key)
                raise
        self.record(leaf.name, spec)

    def sign(
        self,
        key: Path,
        subj: str,
        ca: Path,
        ca_key: Path,
        days: int,
        out: Path,
        extensions: list[str],
    ) -> None:
        with tempfile.TemporaryDirectory(dir=self.output) as tmp:
            csr = Path(tmp) / "request.csr"
            self.ssl(
                "req",
                "-utf8",
                "-new",
                "-key",
                str(key),
                "-subj",
                subj,
                "-out",
                str(csr),
            )
            self.sign_request(csr, ca, ca_key, days, out, extensions)

    def sign_request(
        self,
        csr: Path,
        ca: Path,
        ca_key: Path,
        days: int,
        out: Path,
        extensions: list[str],
    ) -> None:
        extensions = [
            *extensions,
            "subjectKeyIdentifier=hash",
            "authorityKeyIdentifier=keyid",
        ]
        with tempfile.TemporaryDirectory(dir=self.output) as tmp:
            extfile = Path(tmp) / "extensions"
            extfile.write_text("\n".join(extensions) + "\n")
            self.ssl(
                "x509", "-req", "-in", str(csr), "-days", str(days),
                "-CA", str(ca), "-CAkey", str(ca_key),
                "-extfile", str(extfile), "-out", str(out),
            )  # fmt: skip
        out.chmod(0o644)


def main() -> int:
    logging.basicConfig(format="%(name)s: %(levelname)s: %(message)s", level="INFO")
    os.umask(0o077)
    try:
        missing = [v for v in ("OUTPUT", "NAME", "LEAVES") if not os.environ.get(v)]
        if missing:
            raise PkiError(f"set {', '.join(missing)}")
        leaves = parse_leaves(os.environ["LEAVES"])
        pki = Pki(Path(os.environ["OUTPUT"]), os.environ.get("OPENSSL", "openssl"))
        pki.run(
            os.environ["NAME"],
            leaves,
            external_root=bool(os.environ.get("EXTERNAL_ROOT")),
            chain=os.environ.get("CHAIN", ""),
            requests=parse_requests(os.environ.get("CSRS") or "{}", leaves),
            issuer=Path(os.environ["ISSUER"]) if os.environ.get("ISSUER") else None,
            root_dir=Path(os.environ["ROOT_DIR"]) if os.environ.get("ROOT_DIR") else None,
        )
    except PkiError as error:
        LOG.error("%s", error)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
