"""Disposable encrypted loopback app for the Flutter request protocol test."""
import json
import sys
from pathlib import Path
from threading import Thread

from werkzeug.serving import make_server

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from community_harness import Harness
from crypto import generate_rsa_keys


def main():
    private, _, _, pem, _ = generate_rsa_keys()
    h = Harness({'transport_encryption_mode': 'required'}, private_key=private)
    try:
        h.contact.notify_users = lambda items, **_: h.notifications.add_events(items)
        h.contact.notify_user = lambda uid, event, **_: h.notifications.add_event(uid, event)
        secret = h.config_path.parent / 'secret'
        secret.mkdir(exist_ok=True)
        (secret / 'pub.pem').write_bytes(pem)
        owner, password = h.make_user('owner')
        guest, _ = h.make_user('guest')
        gid = h.groups.create_group(owner, 'loopback', '', '')
        with make_server('127.0.0.1', 0, h.app) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            print(json.dumps(dict(port=server.server_port, owner=owner, guest=guest,
                                  password=password, gid=gid)), flush=True)
            # The client closes stdout after reading the one-line handshake.
            sys.stdout = sys.stderr
            sys.stdin.readline()
            server.shutdown()
    finally:
        h.close()


if __name__ == '__main__':
    main()
