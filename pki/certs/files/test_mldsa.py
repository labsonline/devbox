# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for mldsa.py. They need OpenSSL 3.5 or later.

Run from this directory: uv run --python 3.14 python -m unittest
"""

import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import mldsa


def openssl_supported() -> bool:
    """True when the openssl on PATH can issue ML-DSA certificates."""
    try:
        mldsa.Pki(Path(".")).check_version()
    except mldsa.PkiError:
        return False
    return True


needs_openssl = unittest.skipUnless(openssl_supported(), "needs OpenSSL 3.5 or later")

SERVER = {
    "common_name": "kms.example.com",
    "usage": "server",
    "dns_names": ["kms.example.com"],
    "ip_addresses": ["127.0.0.1"],
}
CLIENT = {"common_name": "admin", "usage": "client"}


def leaves(**specs: dict) -> list[mldsa.Leaf]:
    return mldsa.parse_leaves(json.dumps(specs))


class ParseTests(unittest.TestCase):
    def test_rejects_bad_definitions(self) -> None:
        bad = [
            {"intermediate": CLIENT},
            {"ca": CLIENT},
            {"web-key": CLIENT},
            {"../escape": CLIENT},
            {"web": {**CLIENT, "usage": "both"}},
            {"web": {**SERVER, "dns_names": ["a,DNS:b"]}},
            {"web": {**SERVER, "ip_addresses": ["not-an-ip"]}},
            {"web": {**SERVER, "ip_addresses": ["fe80::1%eth0"]}},
            {"web": {"common_name": "web", "usage": "server"}},
            {"web": None},
            {"web": []},
            {"web": {**SERVER, "dns_names": "web.example.com"}},
            {"web": {**SERVER, "usage": []}},
            {"web": {**SERVER, "common_name": ["x"]}},
            {"web": {**SERVER, "ip_addresses": [1]}},
        ]
        for spec in bad:
            with self.subTest(spec=spec), self.assertRaises(mldsa.PkiError):
                mldsa.parse_leaves(json.dumps(spec))

    def test_rejects_reserved_names_in_any_case(self) -> None:
        # On a case-insensitive filesystem these overwrite the CA files.
        for name in ("CA", "Root", "Intermediate", "Ca-Bundle", "foo-KEY", "Web-Key"):
            with self.subTest(name=name), self.assertRaises(mldsa.PkiError):
                mldsa.parse_leaves(json.dumps({name: CLIENT}))

    def test_rejects_names_that_differ_only_by_case(self) -> None:
        with self.assertRaises(mldsa.PkiError):
            mldsa.parse_leaves(json.dumps({"Web": CLIENT, "web": CLIENT}))


@needs_openssl
class IssueTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name) / "mldsa"
        self.pki = mldsa.Pki(self.dir)
        self.pki.run("Test", leaves(server=SERVER, client=CLIENT))

    def read(self, name: str) -> bytes:
        return (self.dir / name).read_bytes()

    def test_chain_verifies_with_expected_algorithms(self) -> None:
        root = str(self.dir / "ca.pem")
        intermediate = str(self.dir / "intermediate.pem")
        chain = ["-CAfile", root, "-untrusted", intermediate]
        for name in ("server", "client"):
            self.assertTrue(self.pki.verifies(self.dir / f"{name}.pem", *chain))
        text = self.pki.ssl(
            "x509", "-in", str(self.dir / "server.pem"), "-noout", "-text"
        )
        self.assertIn("ML-DSA-65", text)
        self.assertIn("ML-DSA-87", text)
        self.assertEqual((self.dir / "server-key.pem").stat().st_mode & 0o777, 0o600)
        # Certificates are public material (other users read them); only keys are private.
        for cert in (
            "ca.pem",
            "intermediate.pem",
            "intermediate-full.pem",
            "server.pem",
        ):
            self.assertEqual((self.dir / cert).stat().st_mode & 0o777, 0o644, cert)

    def test_non_ascii_names_are_encoded_as_utf8(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pki = mldsa.Pki(Path(tmp) / "mldsa")
            pki.run("Société", leaves(server={**SERVER, "common_name": "café"}))
            subject = pki.ssl(
                "x509", "-in", str(Path(tmp) / "mldsa" / "server.pem"), "-noout",
                "-subject", "-nameopt", "RFC2253",
            )  # fmt: skip
        # RFC 2253 escapes the UTF-8 bytes of é (C3 A9); Latin-1 input would give C3 83 C2 A9.
        self.assertIn("CN=caf\\C3\\A9,", subject)

    def test_rerun_changes_nothing(self) -> None:
        before = {p.name: p.read_bytes() for p in self.dir.iterdir()}
        self.pki.run("Test", leaves(server=SERVER, client=CLIENT))
        self.assertEqual(before, {p.name: p.read_bytes() for p in self.dir.iterdir()})

    def test_changed_leaf_is_reissued_alone(self) -> None:
        server, client = self.read("server.pem"), self.read("client.pem")
        changed = {**SERVER, "dns_names": ["other.example.com"]}
        self.pki.run("Test", leaves(server=changed, client=CLIENT))
        self.assertNotEqual(server, self.read("server.pem"))
        self.assertEqual(client, self.read("client.pem"))

    def test_intermediate_reissue_keeps_its_key(self) -> None:
        key = self.read("intermediate-key.pem")
        (self.dir / "intermediate.pem").unlink()
        self.pki.run("Test", leaves(server=SERVER))
        self.assertEqual(key, self.read("intermediate-key.pem"))

    def test_mismatched_key_is_reissued(self) -> None:
        # A crash between the two renames leaves a key that does not fit.
        server = self.read("server.pem")
        shutil.copyfile(self.dir / "client-key.pem", self.dir / "server-key.pem")
        self.pki.run("Test", leaves(server=SERVER, client=CLIENT))
        self.assertNotEqual(server, self.read("server.pem"))
        cert, key = self.dir / "server.pem", self.dir / "server-key.pem"
        self.assertTrue(self.pki.pair_matches(cert, key))

    def test_failed_certificate_swap_restores_the_old_key(self) -> None:
        key = self.read("server-key.pem")
        cert = self.read("server.pem")
        changed = {**SERVER, "dns_names": ["other.example.com"]}
        real = os.replace

        def failing(src: object, dst: object) -> None:
            if Path(str(dst)).name == "server.pem":
                raise OSError("simulated I/O error")
            real(src, dst)

        with mock.patch("mldsa.os.replace", side_effect=failing):
            with self.assertRaises(OSError):
                self.pki.run("Test", leaves(server=changed))
        self.assertEqual(key, self.read("server-key.pem"))
        self.assertEqual(cert, self.read("server.pem"))

    def test_root_that_does_not_fit_its_key_is_an_error(self) -> None:
        shutil.copyfile(self.dir / "intermediate-key.pem", self.dir / "ca-key.pem")
        with self.assertRaises(mldsa.PkiError):
            self.pki.run("Test", leaves(server=SERVER))

    def test_verify_failure_is_false_but_tool_errors_are_raised(self) -> None:
        other = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, other)
        mldsa.Pki(other / "mldsa").run("Other", leaves(server=SERVER))
        chain = ["-CAfile", str(other / "mldsa" / "ca.pem")]
        self.assertFalse(self.pki.verifies(self.dir / "server.pem", *chain))

        broken = mldsa.Pki(self.dir, openssl=shutil.which("false") or "false")
        with self.assertRaises(mldsa.OpenSslError):
            broken.verifies(self.dir / "server.pem", *chain)

    def test_a_root_without_its_subject_record_is_not_trusted(self) -> None:
        (self.dir / ".ca.spec").unlink()
        with self.assertRaises(mldsa.PkiError):
            self.pki.run("Test", leaves(server=SERVER))

    def test_a_loose_output_directory_is_tightened(self) -> None:
        self.dir.chmod(0o755)
        self.pki.run("Test", leaves(server=SERVER, client=CLIENT))
        self.assertEqual(self.dir.stat().st_mode & 0o777, 0o700)

    def test_the_root_carries_a_key_identifier(self) -> None:
        text = self.pki.ssl("x509", "-in", str(self.dir / "ca.pem"), "-noout", "-text")
        self.assertIn("Subject Key Identifier", text)

    def test_missing_ca_key_is_never_replaced(self) -> None:
        (self.dir / "ca-key.pem").unlink()
        with self.assertRaises(mldsa.PkiError):
            self.pki.run("Test", leaves(server=SERVER))
        self.assertFalse((self.dir / "ca-key.pem").exists())


if __name__ == "__main__":
    unittest.main()
