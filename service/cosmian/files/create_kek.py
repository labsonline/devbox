#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
"""Create an AES-256 key inside the KMS's HSM through the KMIP JSON API.

Cosmian creates a key inside an HSM when the Create request carries the unique
identifier, in the form hsm::<slot>::<key id>. Only the KMS's HSM admin user may do
this, so the request authenticates with that user's client certificate.

It runs on the image's Python 3 and the standard library, outside uv: the image has
no uv and no third-party package.

Usage: create_kek.py UID

Environment:
    KMS_URL        base URL of the KMS (default https://127.0.0.1:9998)
    KMIP_CA_CERT   CA that signed the server certificate
    KMIP_CLIENT_CERT, KMIP_CLIENT_KEY   the HSM admin's client certificate and key
    KMIP_WAIT      seconds to retry while the KMS starts (default 60)
"""

import json
import logging
import os
import ssl
import sys
import time
import urllib.error
import urllib.request
from typing import Any

LOG = logging.getLogger("create-kek")

# Encrypt (4) and Decrypt (8): the KEK only wraps and unwraps stored keys.
USAGE_MASK = 12


class KekError(Exception):
    """The KEK could not be created."""


class KmsUnavailableError(KekError):
    """The KMS answered that it is not ready (429, 502, 503 or 504): worth another try."""


UNAVAILABLE = frozenset({429, 502, 503, 504})


def create_request(uid: str) -> dict[str, Any]:
    """KMIP 2.1 Create for an AES-256 key with the given unique identifier."""
    return {
        "tag": "Create",
        "type": "Structure",
        "value": [
            {"tag": "ObjectType", "type": "Enumeration", "value": "SymmetricKey"},
            {
                "tag": "Attributes",
                "type": "Structure",
                "value": [
                    {
                        "tag": "CryptographicAlgorithm",
                        "type": "Enumeration",
                        "value": "AES",
                    },
                    {"tag": "CryptographicLength", "type": "Integer", "value": 256},
                    {
                        "tag": "CryptographicUsageMask",
                        "type": "Integer",
                        "value": USAGE_MASK,
                    },
                    {
                        "tag": "ObjectType",
                        "type": "Enumeration",
                        "value": "SymmetricKey",
                    },
                    {"tag": "UniqueIdentifier", "type": "TextString", "value": uid},
                ],
            },
        ],
    }


def get_request(uid: str) -> dict[str, Any]:
    """KMIP 2.1 Get of the key's attributes, to see whether it already exists."""
    return {
        "tag": "GetAttributes",
        "type": "Structure",
        "value": [{"tag": "UniqueIdentifier", "type": "TextString", "value": uid}],
    }


def unique_identifier(response: dict[str, Any]) -> str:
    """The key id from a CreateResponse."""
    if response.get("tag") != "CreateResponse":
        raise KekError(f"unexpected response: {json.dumps(response)[:300]}")
    for item in response.get("value", []):
        if item.get("tag") == "UniqueIdentifier":
            return str(item["value"])
    raise KekError("the response has no UniqueIdentifier")


def post(url: str, body: dict[str, Any], context: ssl.SSLContext | None) -> dict:
    """POST a TTLV JSON message and return the decoded reply."""
    request = urllib.request.Request(  # nosec B310 - the URL is the local KMS
        url,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(  # nosec B310
            request, context=context, timeout=30
        ) as reply:
            return json.load(reply)
    except ValueError as error:  # json.JSONDecodeError: a proxy page or an empty body
        raise KekError(f"the KMS did not answer with JSON: {error}") from error
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:300]
        failure = KmsUnavailableError if error.code in UNAVAILABLE else KekError
        raise failure(f"the KMS answered {error.code}: {detail}") from error


def tls_context(ca: str, cert: str, key: str) -> ssl.SSLContext:
    """Verify the server against the CA; present the HSM admin's certificate."""
    context = ssl.create_default_context(cafile=ca)
    # The KMS is reached on the loopback address, which its certificate may not name.
    context.check_hostname = False
    context.load_cert_chain(cert, key)
    return context


def create_kek(url: str, uid: str, context: ssl.SSLContext | None, wait: float) -> str:
    """Create the key, retrying while the KMS is still starting."""
    deadline = time.monotonic() + wait
    endpoint = f"{url}/kmip/2_1"
    while True:
        try:
            try:
                # A first start that stopped after creating the key must not fail forever.
                reply = post(endpoint, get_request(uid), context)
                if reply.get("tag") == "GetAttributesResponse":
                    LOG.info("%s already exists", uid)
                    return uid
            except KmsUnavailableError:
                raise  # the KMS is still starting: retry instead of creating blind
            except KekError:
                pass  # no such key (or not readable): create it
            return unique_identifier(post(endpoint, create_request(uid), context))
        except (
            urllib.error.URLError,
            ConnectionError,
            TimeoutError,
            KmsUnavailableError,
        ) as error:
            if time.monotonic() >= deadline:
                raise KekError(f"cannot reach the KMS at {url}: {error}") from error
            time.sleep(2)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(format="%(name)s: %(message)s", level="INFO", stream=sys.stderr)
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1 or args[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if args and args[0] in ("-h", "--help") else 2
    env = os.environ
    try:
        context = tls_context(
            env["KMIP_CA_CERT"], env["KMIP_CLIENT_CERT"], env["KMIP_CLIENT_KEY"]
        )
        uid = create_kek(
            env.get("KMS_URL", "https://127.0.0.1:9998"),
            args[0],
            context,
            float(env.get("KMIP_WAIT", "60")),
        )
    except KeyError as error:
        LOG.error("set %s", error.args[0])
        return 2
    except (KekError, OSError, ssl.SSLError) as error:
        LOG.error("%s", error)
        return 1
    print(uid)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
