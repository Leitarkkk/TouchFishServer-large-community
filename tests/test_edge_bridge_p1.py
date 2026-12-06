import asyncio
import json
import os
import struct
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from argon2 import PasswordHasher

import crypto
from channel import InstantConnect
from db.group import GroupDb
from db.messages import MessagesDb
from db.punishments import PunishmentsDb
from db.user import UserDb


def _pack(obj: dict) -> bytes:
    body = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return struct.pack("!I", len(body)) + body


async def _read_bridge_frame(reader: asyncio.StreamReader) -> dict:
    hdr = await asyncio.wait_for(reader.readexactly(4), timeout=3.0)
    length = struct.unpack("!I", hdr)[0]
    body = await asyncio.wait_for(reader.readexactly(length), timeout=3.0)
    return json.loads(body.decode("utf-8"))


async def _read_until(reader: asyncio.StreamReader, predicate, timeout: float = 3.0):
    deadline = time.monotonic() + timeout
    seen = []
    while True:
        rem = max(0.05, deadline - time.monotonic())
        msg = await asyncio.wait_for(_read_bridge_frame(reader), timeout=rem)
        seen.append(msg)
        if predicate(msg):
            return msg, seen


def _make_bridge_core(tmp_dir, cfg_dict):
    port = 18911
    res_dir = Path(tmp_dir) / "res" / str(port)
    (res_dir / "db").mkdir(parents=True, exist_ok=True)
    res_dir.joinpath("config.json").write_text(json.dumps(cfg_dict), encoding="utf-8")

    pri_key, pub_key, *_ = crypto.generate_rsa_keys()
    hasher = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
    udb = UserDb(hasher, str(res_dir / "db" / "user.db"), port, port + 1)
    udb.create_user_table()
    udb.create_friend_table()
    gdb = GroupDb(str(res_dir / "db" / "group.db"), port, config_reader=lambda: cfg_dict)
    mdb = MessagesDb(str(res_dir / "db" / "messages.db"), port)
    pdb = PunishmentsDb(str(res_dir / "db" / "punishments.db"), port)

    old_cwd = os.getcwd()
    os.chdir(tmp_dir)
    try:
        with (patch("channel.crypto.load_pri", return_value=pri_key),
              patch.object(InstantConnect, "_start_cleanup_thread")):
            ic = InstantConnect(
                port, port + 1, Mock(), udb, mdb, gdb,
                file_cursor=None, jwt_secret="test-secret-0123456789abcdef", jwt_key_store=None,
                punishments_cursor=pdb,
            )
    finally:
        os.chdir(old_cwd)
    return ic, udb, gdb, mdb, pdb, res_dir


class EdgeBridgeTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.cfg = {
            "transport_encryption_mode": "required",
            "edge_bridge_secret": "bridge-secret-xyz",
            "ws_msg_rate_limit": 0,
            "ws_auth_rate_limit": 0,
        }
        self.ic, self.udb, self.gdb, self.mdb, self.pdb, self.res_dir = _make_bridge_core(
            self._tmp.name, self.cfg
        )
        now = time.time()
        self.uids = []
        for idx in range(1, 5):
            uname = f"user_{idx}_test"
            self.udb.user_create(uname, "Password123!", now, f"{uname}@example.com")
            self.uids.append(self.udb.username_query(uname)[0][0])
        # Make u1 & u2 friends; create a group with u1, u2, u3
        self.udb.add_friend_accepted(self.uids[0], self.uids[1]) if hasattr(self.udb, "add_friend_accepted") else None
        self.udb.execute(
            "INSERT INTO friendship (user1, user2, relationship, adder) VALUES (?, ?, 'friend', ?)",
            (min(self.uids[0], self.uids[1]), max(self.uids[0], self.uids[1]), self.uids[0]),
        )
        self.gid = self.gdb.create_group(self.uids[0], "BridgeGroup", "", "")
        self.gdb.add_member(self.gid, self.uids[1])
        self.gdb.add_member(self.gid, self.uids[2])

    def tearDown(self):
        for db_obj in (self.udb, self.gdb, self.mdb, self.pdb):
            try:
                db_obj.close_all()
            except Exception:
                pass
        self._tmp.cleanup()

    def test_edge_bridge_auth_1v1_fanout_kick_refresh_and_cleanup(self):
        async def scenario():
            srv = await self.ic.start_edge_bridge(port=0)
            bridge_port = srv.sockets[0].getsockname()[1]
            try:
                # 1. Wrong secret rejected
                r_bad, w_bad = await asyncio.open_connection("127.0.0.1", bridge_port)
                w_bad.write(_pack({"op": "hello", "secret": "wrong-secret"}))
                await w_bad.drain()
                msg = await _read_bridge_frame(r_bad)
                self.assertEqual(msg.get("op"), "error")
                w_bad.close()

                # 2. Valid hello
                reader, writer = await asyncio.open_connection("127.0.0.1", bridge_port)
                writer.write(_pack({"op": "hello", "secret": "bridge-secret-xyz"}))
                await writer.drain()
                hello_ok = await _read_bridge_frame(reader)
                self.assertEqual(hello_ok, {"op": "hello_ok"})

                # 3. Open 3 virtual connections & authenticate them
                for i, uid in enumerate(self.uids[:3], 1):
                    cid = f"c-{i}"
                    writer.write(_pack({"op": "open", "cid": cid, "ip": f"10.0.0.{i}", "headers": {}}))
                    writer.write(_pack({
                        "op": "recv",
                        "cid": cid,
                        "payload": json.dumps({"type": "AUTH.LOGIN", "uid": uid, "password": "Password123!"}),
                    }))
                await writer.drain()

                authed = set()
                while len(authed) < 3:
                    frame = await _read_bridge_frame(reader)
                    if frame.get("op") == "send":
                        payload = json.loads(frame["payload"])
                        if payload.get("type") == "AUTH.LOGIN_SUCCEEDED":
                            authed.add(frame["cid"])
                self.assertEqual(authed, {"c-1", "c-2", "c-3"})

                # 4. refresh_config("required") must NOT kick _EdgeClientProxy
                orig_cwd = os.getcwd()
                os.chdir(self._tmp.name)
                try:
                    self.assertTrue(self.ic.refresh_config())
                finally:
                    os.chdir(orig_cwd)
                await asyncio.sleep(0.05)
                self.assertTrue(all(u in self.ic.connected_clients for u in self.uids[:3]))

                # 5. 1v1 message from u1 -> u2 routed back through bridge
                writer.write(_pack({
                    "op": "recv",
                    "cid": "c-1",
                    "payload": json.dumps({
                        "type": "message.plain",
                        "client_mid": "cm-1",
                        "content": {"send_to": f"U{self.uids[1]}", "plain": "hello-via-bridge"},
                    }),
                }))
                await writer.drain()
                msg_frame, _ = await _read_until(
                    reader,
                    lambda m: (
                        (m.get("op") == "send" and m.get("cid") == "c-2")
                        or (m.get("op") == "fanout" and "c-2" in m.get("cids", []))
                    ) and '"hello-via-bridge"' in m.get("payload", ""),
                )
                self.assertIn("hello-via-bridge", msg_frame["payload"])

                # 6. Group broadcast -> single batched `fanout` frame covering recipient cids!
                writer.write(_pack({
                    "op": "recv",
                    "cid": "c-1",
                    "payload": json.dumps({
                        "type": "message.plain",
                        "client_mid": "cm-2",
                        "content": {"send_to": f"G{self.gid}", "plain": "hello-group-fanout"},
                    }),
                }))
                await writer.drain()
                fanout_frame, _ = await _read_until(
                    reader,
                    lambda m: m.get("op") == "fanout" and "hello-group-fanout" in m.get("payload", ""),
                )
                self.assertTrue({"c-2", "c-3"}.issubset(set(fanout_frame["cids"])))

                # 7. Disconnect c-3 cleanly -> removes u3 from connected_clients
                writer.write(_pack({"op": "close", "cid": "c-3"}))
                await writer.drain()
                await asyncio.sleep(0.05)
                self.assertNotIn(self.uids[2], self.ic.connected_clients)

                # 8. Core kick (closing proxy) emits close_cid frame over bridge
                u2_ws = next(iter(self.ic.connected_clients[self.uids[1]]))
                await u2_ws.close(code=1008, reason="session_revoked")
                close_msg, _ = await _read_until(
                    reader,
                    lambda m: m.get("op") == "close_cid" and m.get("cid") == "c-2",
                )
                self.assertEqual(close_msg["code"], 1008)
                self.assertEqual(close_msg["reason"], "session_revoked")

                # 9. Drop entire bridge connection -> cleans up remaining connected_clients (u1)
                writer.close()
                await writer.wait_closed()
                await asyncio.sleep(0.08)
                self.assertNotIn(self.uids[0], self.ic.connected_clients)
            finally:
                srv.close()
                await srv.wait_closed()

        asyncio.run(scenario())
