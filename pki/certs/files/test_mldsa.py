# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for mldsa.py. They need OpenSSL 3.5 or later.

Run from this directory: uv run --python 3.14 python -m unittest
"""

import json
import tempfile
import unittest
from pathlib import Path

import mldsa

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
        ]
        for spec in bad:
            with self.subTest(spec=spec), self.assertRaises(mldsa.PkiError):
                mldsa.parse_leaves(json.dumps(spec))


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

    def test_missing_ca_key_is_never_replaced(self) -> None:
        (self.dir / "ca-key.pem").unlink()
        with self.assertRaises(mldsa.PkiError):
            self.pki.run("Test", leaves(server=SERVER))
        self.assertFalse((self.dir / "ca-key.pem").exists())


if __name__ == "__main__":
    unittest.main()
