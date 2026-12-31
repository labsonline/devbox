# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for the external-root and request-signing modes of mldsa.py.

Run from this directory: uv run --python 3.14 python -m unittest
"""

import json
import tempfile
import unittest
from pathlib import Path

import mldsa
from test_mldsa import CLIENT, SERVER, leaves, needs_openssl


class RequestNameTests(unittest.TestCase):
    def test_rejects_names_that_would_overwrite_files(self) -> None:
        for name in ["ca", "Intermediate", "x-key", "x-chain", "../x", "web"]:
            with self.subTest(name=name), self.assertRaises(mldsa.PkiError):
                mldsa.parse_requests(json.dumps({name: "pem"}), leaves(web=CLIENT))

    def test_rejects_a_request_that_is_not_text(self) -> None:
        with self.assertRaises(mldsa.PkiError):
            mldsa.parse_requests('{"site": 1}', [])


@needs_openssl
class ExternalRootTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = mldsa.Pki(Path(tmp.name) / "root")
        self.site = mldsa.Pki(Path(tmp.name) / "site")
        self.leaves = leaves(web=SERVER)

    def request(self) -> str:
        self.site.run("vision", self.leaves, external_root=True)
        return (self.site.output / "intermediate.csr").read_text()

    def chain(self, request: str) -> str:
        self.root.run("testplay", [], requests={"vision": request})
        return (self.root.output / "vision-chain.pem").read_text()

    def test_no_leaf_is_issued_before_the_request_is_signed(self) -> None:
        self.request()
        self.assertFalse((self.site.output / "web.pem").exists())
        self.assertFalse((self.site.output / "ca.pem").exists())
        self.assertFalse((self.site.output / "ca-key.pem").exists())

    def test_leaves_verify_against_the_shared_root(self) -> None:
        self.site.run(
            "vision", self.leaves, external_root=True, chain=self.chain(self.request())
        )
        self.assertTrue(
            self.site.verifies(
                self.site.output / "web.pem",
                "-CAfile", str(self.root.output / "ca.pem"),
                "-untrusted", str(self.site.output / "intermediate.pem"),
            )  # fmt: skip
        )

    def test_reruns_keep_the_request_and_the_certificates(self) -> None:
        request = self.request()
        chain = self.chain(request)
        self.site.run("vision", self.leaves, external_root=True, chain=chain)
        web = (self.site.output / "web.pem").read_text()
        self.assertEqual(self.request(), request)
        self.assertEqual(self.chain(request), chain)
        self.site.run("vision", self.leaves, external_root=True, chain=chain)
        self.assertEqual((self.site.output / "web.pem").read_text(), web)

    def test_rejects_a_chain_signed_for_another_key(self) -> None:
        self.request()
        other = mldsa.Pki(self.site.output.with_name("other"))
        other.run("other", [], external_root=True)
        chain = self.chain((other.output / "intermediate.csr").read_text())
        with self.assertRaisesRegex(mldsa.PkiError, "not for this CA's key"):
            self.site.run("vision", self.leaves, external_root=True, chain=chain)
        self.assertFalse((self.site.output / "intermediate.pem").exists())

    def test_rejects_a_chain_without_its_root(self) -> None:
        only = self.chain(self.request()).split("-----END CERTIFICATE-----")[0]
        with self.assertRaisesRegex(mldsa.PkiError, "then the root"):
            self.site.run(
                "vision",
                self.leaves,
                external_root=True,
                chain=only + "-----END CERTIFICATE-----\n",
            )

    def test_a_directory_with_its_own_root_is_refused(self) -> None:
        self.site.run("vision", [])
        with self.assertRaisesRegex(mldsa.PkiError, "root key of its own"):
            self.site.run("vision", [], external_root=True)

    def test_leaves_are_issued_by_another_directory(self) -> None:
        chain = self.chain(self.request())
        self.site.run("vision", [], external_root=True, chain=chain)
        leaf = mldsa.Pki(self.site.output.with_name("leaves"))
        leaf.run("vision", self.leaves, issuer=self.site.output)
        self.assertFalse((leaf.output / "intermediate-key.pem").exists())
        self.assertTrue(
            leaf.verifies(
                leaf.output / "web.pem",
                "-CAfile", str(self.root.output / "ca.pem"),
                "-untrusted", str(self.site.output / "intermediate.pem"),
            )  # fmt: skip
        )

    def test_an_issuer_without_a_signed_intermediate_is_refused(self) -> None:
        self.request()
        leaf = mldsa.Pki(self.site.output.with_name("leaves"))
        with self.assertRaisesRegex(mldsa.PkiError, "apply that CA first"):
            leaf.run("vision", self.leaves, issuer=self.site.output)

    def test_an_intermediate_is_signed_with_another_root_directory(self) -> None:
        self.root.run("testplay", [])
        self.site.run("vision", [], root_dir=self.root.output)
        self.assertFalse((self.site.output / "ca-key.pem").exists())
        leaf = mldsa.Pki(self.site.output)
        leaf.run("vision", self.leaves, issuer=self.site.output)
        self.assertTrue(
            leaf.verifies(
                self.site.output / "web.pem",
                "-CAfile", str(self.root.output / "ca.pem"),
                "-untrusted", str(self.site.output / "intermediate.pem"),
            )  # fmt: skip
        )

    def test_a_pending_request_becomes_a_locally_signed_intermediate(self) -> None:
        self.request()
        self.root.run("testplay", [])
        self.site.run("vision", [], root_dir=self.root.output)
        self.assertTrue(
            self.site.verifies(
                self.site.output / "intermediate.pem",
                "-CAfile", str(self.root.output / "ca.pem"),
            )  # fmt: skip
        )

    def test_a_root_directory_without_a_root_is_refused(self) -> None:
        with self.assertRaisesRegex(mldsa.PkiError, "apply the root first"):
            self.site.run("vision", [], root_dir=self.root.output)

    def test_an_external_ca_cannot_sign_requests(self) -> None:
        with self.assertRaises(mldsa.PkiError):
            self.site.run("vision", [], external_root=True, requests={"x": "pem"})


if __name__ == "__main__":
    unittest.main()
