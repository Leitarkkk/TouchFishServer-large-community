"""Shared harness: a real Flask app (web.main) backed by temp SQLite DBs."""
import json
import os
import tempfile
import time
from pathlib import Path
from types import SimpleNamespace

from argon2 import PasswordHasher

import db
import web

_PORT = [21000]


class Harness:
    def __init__(self, cfg=None, *, private_key=None, contact=None, pub_pem=None):
        self.pub_pem = pub_pem
        self.private_key = private_key
        self.contact = contact or SimpleNamespace(
            refresh_config=lambda: None, notify_user=lambda *a, **kw: None,
            push_message=lambda *a: None, emit_private_read_receipt=lambda *a: None,
            push_recall=lambda uid, event: self.recalls.append((uid, event)),
            push_group_recall=lambda uids, event: self.recalls.extend((uid, event) for uid in uids),
        )
        self.tmp = tempfile.TemporaryDirectory()
        self.orig_cwd = os.getcwd()
        _PORT[0] += 2
        self.port_api, self.port_tcp = _PORT[0], _PORT[0] + 1
        res = Path(self.tmp.name) / "res" / str(self.port_api)
        (res / "db").mkdir(parents=True)
        base_cfg = {
            "transport_encryption_mode": "optional",
            "rate_limits": {},
            "min_username_length": 4,
            "min_password_length": 1,
            "allow_register": True,
        }
        base_cfg.update(cfg or {})
        (res / "config.json").write_text(json.dumps(base_cfg), encoding="utf-8")
        self.config_path = res / "config.json"
        hasher = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
        d = lambda name: str(res / "db" / (name + ".db"))
        p = self.port_api
        self.users = db.UserDb(hasher, d("user"), p, self.port_tcp)
        self.users.create_user_table()
        self.users.create_friend_table()
        self.forum = db.ForumDb(d("forum"), p, self.port_tcp)
        self.files = db.FileDb(d("file"), p)
        self.notifications = db.NotificationsDb(d("notification"), p)
        self.messages = db.MessagesDb(d("messages"), p)
        self.groups = db.GroupDb(d("group"), p)
        self.stickers = db.StickerDb(d("sticker"), p)
        self.tickets = db.TicketsDb(d("ticket"), p)
        self.punishments = db.PunishmentsDb(d("punish"), p)
        self.invites = db.InviteDb(d("invite"), p)
        self.recalls = []
        self.reports = db.ReportsDb(d("reports"), p)
        self.extra = {"invite_cursor": self.invites, "reports_cursor": self.reports}
        try:
            os.chdir(self.tmp.name)
            self.app = self._build()
            self.client = self.app.test_client()
        except Exception:
            self.close()
            raise

    def _build(self):
        self.contact = SimpleNamespace(refresh_config=lambda: None)
        return web.main(
            self.port_api, self.port_tcp, self.pub_pem, self.private_key, None,
            self.users, self.forum, self.files, self.notifications,
            self.messages, self.groups,
            self.contact,
            self.stickers,
            jwt_secret=b"test-secret-01234567890123456789", jwt_key_store=object(),
            tickets_cursor=self.tickets, punishments_cursor=self.punishments,
            **self.extra,
        )

    def make_user(self, name, password="Passw0rd!x", stat="user"):
        assert self.users.user_create(name, password, time.time(), name + "@example.com", stat=stat)
        uid = self.users.username_query(name)[0][0]
        return uid, password

    def post(self, path, body, headers=None, detailed=True):
        h = {"X-TF-Plaintext": "1"}
        h.update(headers or {})
        body = dict(body)
        if detailed:
            body.setdefault("detail_error", True)
        r = self.client.post(path, data=json.dumps(body), content_type="application/json", headers=h)
        self.last_status = r.status_code
        try:
            return r.get_json(force=True)
        except Exception:
            return r.data

    def config(self):
        return json.loads(self.config_path.read_text(encoding="utf-8"))

    def close(self):
        os.chdir(self.orig_cwd)
        for cur in (self.users, self.forum, self.files, self.notifications, self.messages,
                    self.groups, self.stickers, self.tickets, self.punishments,
                    *self.extra.values()):
            try:
                cur.close_all()
            except Exception:
                pass
        try:
            self.tmp.cleanup()
        except Exception:
            pass
