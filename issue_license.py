"""Offline issuer utility; never install the signing key on the server."""
import argparse
import base64
import getpass
import json
from pathlib import Path

from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import load_pem_private_key

import community_license as licensing


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--signing-key", required=True, type=Path, help="Ed25519 PKCS8 PEM")
    parser.add_argument("--issuer", required=True, help="public licensor name")
    parser.add_argument("--edition", required=True, choices=("Community", "Pro"))
    parser.add_argument("--expires-at", required=True, type=int, help="exclusive Unix seconds")
    parser.add_argument("--instance-fingerprint", required=True, help="SHA-256 of secret/pub.pem")
    parser.add_argument("--directory-public-key", help="canonical M3 heartbeat public key")
    args = parser.parse_args()
    payload = {
        "version": licensing.VERSION,
        "edition": args.edition,
        "issuer": args.issuer,
        "expires_at": args.expires_at,
        "instance_fingerprint": args.instance_fingerprint,
    }
    try:
        if args.directory_public_key is not None:
            payload["directory_key_fingerprint"] = licensing.directory_key_fingerprint(
                args.directory_public_key
            )
        licensing.validate_payload(payload)
        pem = args.signing_key.read_bytes()
        password = None
        if b"BEGIN ENCRYPTED PRIVATE KEY" in pem:
            password = getpass.getpass("Signing key passphrase: ").encode("utf-8")
        key = load_pem_private_key(pem, password)
        if not isinstance(key, Ed25519PrivateKey):
            parser.error("expected an Ed25519 signing key")
    except (ValueError, TypeError, OSError, UnsupportedAlgorithm) as exc:
        parser.error(str(exc))
    signature = key.sign(licensing.signature_input(payload))
    print(json.dumps({"payload": payload, "signature": base64.b64encode(signature).decode("ascii")}))


if __name__ == "__main__":
    main()
