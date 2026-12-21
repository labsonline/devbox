# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Tests for create_kek.py against a fake KMS on a loopback port."""

import io
import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest import mock

import create_kek


class FakeKms(BaseHTTPRequestHandler):
    seen: list[dict] = []
    status = 200
    existing = False
    reply: dict = {}

    def do_POST(self) -> None:  # noqa: N802 - http.server API
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        type(self).seen.append({"path": self.path, "body": body})
        existing = type(self).existing
        if body["tag"] == "GetAttributes":
            reply, status = (
                ({"tag": "GetAttributesResponse", "value": []}, 200)
                if existing
                else ({"error": "not found"}, 404)
            )
        else:
            reply, status = type(self).reply, type(self).status
        payload = json.dumps(reply).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args: object) -> None:
        pass


def response(uid: str) -> dict:
    return {
        "tag": "CreateResponse",
        "type": "Structure",
        "value": [
            {"tag": "ObjectType", "type": "Enumeration", "value": "SymmetricKey"},
            {"tag": "UniqueIdentifier", "type": "TextString", "value": uid},
        ],
    }


class CreateKekTest(unittest.TestCase):
    def setUp(self) -> None:
        FakeKms.seen = []
        FakeKms.status = 200
        FakeKms.existing = False
        FakeKms.reply = response("hsm::1::kek")
        self.server = HTTPServer(("127.0.0.1", 0), FakeKms)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def test_request_carries_the_uid_and_aes_256(self) -> None:
        body = create_kek.create_request("hsm::1::kek")
        attrs = {i["tag"]: i["value"] for i in body["value"][1]["value"]}
        self.assertEqual(attrs["UniqueIdentifier"], "hsm::1::kek")
        self.assertEqual(attrs["CryptographicLength"], 256)
        self.assertEqual(attrs["CryptographicAlgorithm"], "AES")

    def test_creates_the_key(self) -> None:
        uid = create_kek.create_kek(self.url, "hsm::1::kek", None, 1)
        self.assertEqual(uid, "hsm::1::kek")
        self.assertEqual(FakeKms.seen[-1]["path"], "/kmip/2_1")
        self.assertEqual(FakeKms.seen[-1]["body"]["tag"], "Create")

    def test_existing_key_is_not_created_again(self) -> None:
        FakeKms.existing = True
        uid = create_kek.create_kek(self.url, "hsm::1::kek", None, 1)
        self.assertEqual(uid, "hsm::1::kek")
        self.assertEqual([m["body"]["tag"] for m in FakeKms.seen], ["GetAttributes"])

    def test_http_error_is_reported(self) -> None:
        FakeKms.status = 403
        FakeKms.reply = {"error": "not an HSM admin"}
        with self.assertRaisesRegex(create_kek.KekError, "403"):
            create_kek.create_kek(self.url, "hsm::1::kek", None, 1)

    def test_a_reply_that_is_not_json_is_a_kek_error(self) -> None:
        reply = mock.MagicMock()
        reply.__enter__.return_value = io.BytesIO(b"<html>proxy</html>")
        with mock.patch("urllib.request.urlopen", return_value=reply):
            with self.assertRaisesRegex(create_kek.KekError, "JSON"):
                create_kek.post(self.url, {}, None)

    def test_a_starting_kms_is_retried_until_it_answers(self) -> None:
        remaining = [2]

        class Flaky(FakeKms):
            def do_POST(self) -> None:  # noqa: N802 - http.server API
                if remaining[0] > 0:
                    remaining[0] -= 1
                    self.send_response(503)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                super().do_POST()

        server = HTTPServer(("127.0.0.1", 0), Flaky)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        with mock.patch.object(create_kek.time, "sleep"):
            uid = create_kek.create_kek(
                f"http://127.0.0.1:{server.server_port}", "hsm::1::kek", None, 30
            )
        self.assertEqual(uid, "hsm::1::kek")
        self.assertEqual(remaining[0], 0)

    def test_a_kms_that_stays_unavailable_gives_up_after_the_wait(self) -> None:
        FakeKms.status = 503
        FakeKms.existing = False
        with self.assertRaisesRegex(create_kek.KekError, "503"):
            create_kek.create_kek(self.url, "hsm::1::kek", None, 0)

    def test_unexpected_reply_is_rejected(self) -> None:
        FakeKms.reply = {"tag": "Other", "value": []}
        with self.assertRaises(create_kek.KekError):
            create_kek.create_kek(self.url, "hsm::1::kek", None, 1)

    def test_reply_without_identifier_is_rejected(self) -> None:
        FakeKms.reply = {"tag": "CreateResponse", "value": []}
        with self.assertRaises(create_kek.KekError):
            create_kek.create_kek(self.url, "hsm::1::kek", None, 1)

    def test_unreachable_kms_gives_up_after_the_wait(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        with self.assertRaises(create_kek.KekError):
            create_kek.create_kek(self.url, "hsm::1::kek", None, 0)

    def test_main_needs_the_certificate_variables(self) -> None:
        self.assertEqual(create_kek.main(["hsm::1::kek"]), 2)

    def test_main_rejects_a_wrong_argument_count(self) -> None:
        self.assertEqual(create_kek.main([]), 2)


if __name__ == "__main__":
    unittest.main()
