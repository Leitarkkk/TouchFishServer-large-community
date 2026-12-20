"""Local operator CLI. Writes are deliberately unavailable over HTTP."""

import argparse
import os
import sqlite3
from pathlib import Path

from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from waitress import serve

from . import DirectoryStore, create_app, public_key_b64


def load_key(path: Path) -> Ed25519PrivateKey:
    try:
        key = serialization.load_pem_private_key(path.read_bytes(), password=None)
    except (ValueError, TypeError, UnsupportedAlgorithm) as exc:
        raise ValueError("invalid directory key file") from exc
    if not isinstance(key, Ed25519PrivateKey):
        raise ValueError("expected an Ed25519 directory key")
    return key


def generate_key(path: Path) -> Ed25519PrivateKey:
    key = Ed25519PrivateKey.generate()
    encoded = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    )
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as file:
        if os.name == "posix":
            os.fchmod(fd, 0o600)
        file.write(encoded)
    return key


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=Path("directory.db"))
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ("keygen", "public-key", "serve"):
        sub = commands.add_parser(command)
        sub.add_argument("--key", required=True, type=Path)
        if command == "serve":
            sub.add_argument("--host", default="127.0.0.1")
            sub.add_argument("--port", type=int, default=7788)
    for command in ("register", "approve", "update", "offline"):
        sub = commands.add_parser(command)
        if command != "register":
            sub.add_argument("code")
        if command in ("register", "update"):
            required = command == "register"
            sub.add_argument("--name", required=required)
            sub.add_argument("--base-url", required=required)
            sub.add_argument("--public-key-file", type=Path, required=required)
            sub.add_argument("--icon")
            sub.add_argument("--api-min-version", type=int)
            sub.add_argument("--listed", action=argparse.BooleanOptionalAction)

    args = parser.parse_args()
    try:
        if args.command == "keygen":
            print(public_key_b64(generate_key(args.key)))
        elif args.command == "public-key":
            print(public_key_b64(load_key(args.key)))
        elif args.command == "serve":
            app = create_app(args.db, load_key(args.key))
            serve(app, host=args.host, port=args.port)
        else:
            store = DirectoryStore(args.db)
            if args.command == "approve":
                store.approve(args.code)
            elif args.command == "offline":
                store.offline(args.code)
            else:
                fields = {
                    name: getattr(args, name)
                    for name in ("name", "base_url", "icon", "api_min_version", "listed")
                    if getattr(args, name) is not None
                }
                if args.public_key_file is not None:
                    fields["public_key"] = args.public_key_file.read_text("ascii")
                if args.command == "register":
                    print(store.register(**fields))
                else:
                    store.update(args.code, **fields)
    except (OSError, sqlite3.Error, ValueError, RuntimeError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
