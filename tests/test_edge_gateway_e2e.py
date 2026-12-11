import asyncio
import base64
import datetime
import hashlib
import http.client
import json
import os
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import Mock, patch

from argon2 import PasswordHasher
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
import websockets

import crypto
import file as file_mod
import jwt_keys
import jwt_tool
import web
from channel import InstantConnect
from db.file import FileDb
from db.forum import ForumDb
from db.group import GroupDb
from db.messages import MessagesDb
from db.notifications import NotificationsDb
from db.punishments import PunishmentsDb
from db.user import UserDb


NODE_EXE = shutil.which("node") or r"C:\Program Files\nodejs\node.exe"
REPO_ROOT = Path(__file__).resolve().parent.parent
GATEWAY_JS = str(REPO_ROOT / "gateway" / "edge_gateway.mjs")


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _encrypt_envelope(obj: dict, aes_key: bytes, pub_key) -> bytes:
    iv, ct = crypto.aes_encrypt(json.dumps(obj, ensure_ascii=False), aes_key)
    wrapped_key = crypto.encrypt(pub_key, aes_key)
    body = {
        "iv": base64.b64encode(iv).decode("ascii"),
        "key": base64.b64encode(wrapped_key).decode("ascii"),
        "content": base64.b64encode(ct).decode("ascii"),
    }
    return json.dumps(body).encode("utf-8")


def _decrypt_envelope(raw_bytes: bytes, aes_key: bytes):
    env = json.loads(raw_bytes.decode("utf-8"))
    plain = crypto.aes_decrypt(
        base64.b64decode(env["iv"]),
        base64.b64decode(env["content"]),
        aes_key,
    ).decode("utf-8")
    try:
        return json.loads(plain)
    except json.JSONDecodeError:
        return plain


class EdgeGatewayE2ETests(unittest.TestCase):
    @unittest.skipUnless(os.path.exists(NODE_EXE), "Node.js executable required")
    def test_cross_language_crypto_parity(self):
        with tempfile.TemporaryDirectory() as tmp:
            pri_key, pub_key, pri_pem, pub_pem, _ = crypto.generate_rsa_keys()
            pri_path = Path(tmp) / "pri.pem"
            pri_path.write_bytes(pri_pem)

            payloads = [
                b"",
                b"a" * 15,
                b"b" * 16,
                b"c" * 17,
                ("你好 TouchFish 🚀 " * 20).encode("utf-8"),
                os.urandom(65536).hex().encode("ascii"),
            ]
            cases = []
            for key_len in (16, 24, 32):
                aes_key = os.urandom(key_len)
                wrapped_b64 = base64.b64encode(crypto.encrypt(pub_key, aes_key)).decode("ascii")
                for pt in payloads:
                    iv, ct = crypto.aes_encrypt(pt, aes_key)
                    cases.append({
                        "wrapped_b64": wrapped_b64,
                        "iv_b64": base64.b64encode(iv).decode("ascii"),
                        "ct_b64": base64.b64encode(ct).decode("ascii"),
                        "expected_b64": base64.b64encode(pt).decode("ascii"),
                    })

            node_script = """
import crypto from "node:crypto";
import fs from "node:fs";
const pri = crypto.createPrivateKey(fs.readFileSync(process.argv[1]));
const input = JSON.parse(fs.readFileSync(0, "utf8"));
const out = [];
for (const c of input) {
  const aesKey = crypto.privateDecrypt(
    { key: pri, padding: crypto.constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha256" },
    Buffer.from(c.wrapped_b64, "base64")
  );
  const alg = aesKey.length === 16 ? "aes-128-cbc" : (aesKey.length === 24 ? "aes-192-cbc" : "aes-256-cbc");
  const dec = crypto.createDecipheriv(alg, aesKey, Buffer.from(c.iv_b64, "base64"));
  const pt = Buffer.concat([dec.update(Buffer.from(c.ct_b64, "base64")), dec.final()]);
  if (pt.toString("base64") !== c.expected_b64) throw new Error("Decrypt mismatch");
  const iv2 = crypto.randomBytes(16);
  const enc = crypto.createCipheriv(alg, aesKey, iv2);
  const ct2 = Buffer.concat([enc.update(pt), enc.final()]);
  out.push({ key_b64: aesKey.toString("base64"), iv2_b64: iv2.toString("base64"), ct2_b64: ct2.toString("base64"), expected_b64: c.expected_b64 });
}
process.stdout.write(JSON.stringify(out));
"""
            res = subprocess.run(
                [NODE_EXE, "--input-type=module", "-e", node_script, str(pri_path)],
                input=json.dumps(cases).encode("utf-8"),
                capture_output=True,
                check=True,
                timeout=15,
            )
            results = json.loads(res.stdout.decode("utf-8"))
            self.assertEqual(len(results), len(cases))
            for item in results:
                pt_back = crypto.aes_decrypt(
                    base64.b64decode(item["iv2_b64"]),
                    base64.b64decode(item["ct2_b64"]),
                    base64.b64decode(item["key_b64"]),
                )
                self.assertEqual(base64.b64encode(pt_back).decode("ascii"), item["expected_b64"])

    @unittest.skipUnless(os.path.exists(NODE_EXE), "Node.js executable required")
    def test_live_node_edge_plus_python_core_e2e(self):
        with tempfile.TemporaryDirectory() as tmp:
            port_api = _free_port()
            port_tcp = _free_port()
            bridge_port = _free_port()
            edge_ws_port = _free_port()
            edge_http_port = _free_port()
            bridge_secret = "e2e-edge-secret-9988"

            res_dir = Path(tmp) / "res" / str(port_api)
            (res_dir / "db").mkdir(parents=True, exist_ok=True)
            (res_dir / "secret").mkdir(parents=True, exist_ok=True)

            pri_key, pub_key, pri_pem, pub_pem, _ = crypto.generate_rsa_keys()
            pri_path = res_dir / "secret" / "pri.pem"
            pub_path = res_dir / "secret" / "pub.pem"
            pri_path.write_bytes(pri_pem)
            pub_path.write_bytes(pub_pem)

            cfg = {
                "server_name": "EdgeE2E",
                "transport_encryption_mode": "required",
                "edge_bridge_port": bridge_port,
                "edge_bridge_secret": bridge_secret,
                "ws_msg_rate_limit": 0,
                "ws_auth_rate_limit": 0,
                "rate_limits": {"enabled": False},
            }
            (res_dir / "config.json").write_text(json.dumps(cfg), encoding="utf-8")

            hasher = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
            udb = UserDb(hasher, str(res_dir / "db" / "user.db"), port_api, port_tcp)
            udb.create_user_table()
            udb.create_friend_table()
            fdb = ForumDb(str(res_dir / "db" / "forum.db"), port_api, port_tcp)
            fdb.create_forum_table()
            fid = fdb.create_forum("EdgeBoard", 0, "E2E forum")
            gdb = GroupDb(str(res_dir / "db" / "group.db"), port_api, config_reader=lambda: cfg)
            mdb = MessagesDb(str(res_dir / "db" / "messages.db"), port_api)
            ndb = NotificationsDb(str(res_dir / "db" / "notifications.db"), port_api)
            pdb = PunishmentsDb(str(res_dir / "db" / "punishments.db"), port_api)

            now = time.time()
            udb.user_create("edge_alice", "Password123!", now, "a@edge.test", stat="admin")
            udb.user_create("edge_bob", "Password123!", now, "b@edge.test")
            udb.user_create("edge_carol", "Password123!", now, "c@edge.test")
            ua = udb.username_query("edge_alice")[0][0]
            ub = udb.username_query("edge_bob")[0][0]
            uc = udb.username_query("edge_carol")[0][0]
            udb.execute(
                "INSERT INTO friendship (user1, user2, relationship, adder) VALUES (?, ?, 'friend', ?)",
                (min(ua, ub), max(ua, ub), ua),
            )
            gid = gdb.create_group(ua, "EdgeRoom", "", "")
            gdb.add_member(gid, ub)
            gdb.add_member(gid, uc)

            jwt_secret = b"edge-e2e-jwt-secret-0123456789abcdef"
            ks = jwt_keys.KeyStore(str(res_dir / "secret"))

            orig_cwd = os.getcwd()
            os.chdir(tmp)
            core_loop = None
            core_ready = threading.Event()
            core_stop = None
            http_srv = None
            edge_proc = None

            try:
                with patch.object(InstantConnect, "_start_cleanup_thread"):
                    ic = InstantConnect(
                        port_api, port_tcp, ndb, udb, mdb, gdb,
                        file_cursor=None, jwt_secret=jwt_secret, jwt_key_store=ks,
                        punishments_cursor=pdb,
                    )

                app = web.main(
                    port_api, port_tcp, pub_pem, pri_key, None, udb, fdb, None,
                    ndb, mdb, gdb, ic, None,
                    punishments_cursor=pdb, jwt_secret=jwt_secret, jwt_key_store=ks,
                )

                from werkzeug.serving import make_server
                http_srv = make_server("127.0.0.1", port_api, app, threaded=True)
                http_thread = threading.Thread(target=http_srv.serve_forever, daemon=True)
                http_thread.start()

                def run_core():
                    nonlocal core_loop, core_stop
                    core_loop = asyncio.new_event_loop()
                    asyncio.set_event_loop(core_loop)
                    core_stop = asyncio.Event()
                    ic.loop = core_loop

                    async def runner():
                        srv = await ic.start_edge_bridge(bridge_port)
                        core_ready.set()
                        await core_stop.wait()
                        srv.close()
                        await srv.wait_closed()

                    core_loop.run_until_complete(runner())
                    core_loop.close()

                core_thread = threading.Thread(target=run_core, daemon=True)
                core_thread.start()
                self.assertTrue(core_ready.wait(timeout=5.0))

                # Launch multi-worker Node.js v24 Edge Gateway (2 workers with SCHED_RR)
                edge_proc = subprocess.Popen(
                    [
                        NODE_EXE,
                        GATEWAY_JS,
                        "--bind-host", "127.0.0.1",
                        "--ws-port", str(edge_ws_port),
                        "--http-port", str(edge_http_port),
                        "--core-bridge-port", str(bridge_port),
                        "--core-http-port", str(port_api),
                        "--rsa-priv", str(pri_path),
                        "--rsa-pub", str(pub_path),
                        "--bridge-secret", bridge_secret,
                        "--workers", "2",
                        "--max-write-buffer", "8192",
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )

                ready_line = edge_proc.stdout.readline()
                self.assertIn("GATEWAY_READY", ready_line, f"Gateway stderr: {edge_proc.stderr.read() if edge_proc.poll() is not None else ''}")

                # 1. Edge HTTP GET /get_rsa_pub and GET /info
                with urllib.request.urlopen(f"http://127.0.0.1:{edge_http_port}/get_rsa_pub", timeout=3) as r:
                    self.assertEqual(r.status, 200)
                    self.assertEqual(r.read(), pub_pem)
                with urllib.request.urlopen(f"http://127.0.0.1:{edge_http_port}/info", timeout=3) as r:
                    self.assertEqual(r.status, 200)
                    self.assertEqual(json.loads(r.read().decode())["server_name"], "EdgeE2E")

                # 2. Encrypted HTTP POST through Node Edge -> plaintext bridge -> Core -> re-encrypted response
                def post_enc(path, payload):
                    aes_k = crypto.generate_aes_key()
                    body = _encrypt_envelope(payload, aes_k, pub_key)
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{edge_http_port}{path}",
                        data=body,
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5) as r:
                        return _decrypt_envelope(r.read(), aes_k)

                login_resp = post_enc("/auth/login", {"uid": ua, "password": "Password123!", "jwt": True})
                self.assertIn("token", login_resp)
                tok_a = login_resp["token"]

                # Forum post (encrypted POST) + FTS5 search (GET via Edge HTTP)
                post_resp = post_enc("/forum/send_post", {
                    "token": tok_a, "fid": fid,
                    "title": "Hybrid Edge Gateway",
                    "content": "Testing quantum_edge_e2e throughput!",
                })
                if isinstance(post_resp, dict):
                    self.assertTrue(post_resp.get("success"))
                else:
                    self.assertTrue(str(post_resp).endswith("True"))
                with urllib.request.urlopen(
                    f"http://127.0.0.1:{edge_http_port}/forum/search?query=quantum_edge_e2e&fid={fid}",
                    timeout=5,
                ) as r:
                    search_resp = json.loads(r.read().decode("utf-8"))
                self.assertEqual(len(search_resp.get("posts", [])), 1)

                # 3. Encrypted WS E2E through Node Edge (handshake, PING/PONG, 1v1, group fanout, session kick)
                async def ws_scenario():
                    async def connect_ws(uid):
                        ws = await websockets.connect(f"ws://127.0.0.1:{edge_ws_port}", compression=None)
                        k = crypto.generate_aes_key()
                        wrapped = base64.b64encode(crypto.encrypt(pub_key, k)).decode("ascii")
                        await ws.send(json.dumps({"type": "REQ.UPDATE_AES_KEY", "aes_key": wrapped}))

                        def enc(m):
                            iv, c = crypto.aes_encrypt(json.dumps(m), k)
                            return json.dumps({"iv": base64.b64encode(iv).decode(), "content": base64.b64encode(c).decode()})

                        async def recv_dec(skip_presence=True):
                            while True:
                                raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
                                env = json.loads(raw)
                                msg = json.loads(crypto.aes_decrypt(base64.b64decode(env["iv"]), base64.b64decode(env["content"]), k))
                                if skip_presence and msg.get("type") == "presence.update":
                                    continue
                                return msg

                        await ws.send(enc({"type": "AUTH.LOGIN", "uid": uid, "password": "Password123!"}))
                        ok = await recv_dec(skip_presence=False)
                        self.assertEqual(ok["type"], "AUTH.LOGIN_SUCCEEDED")
                        return ws, enc, recv_dec

                    (ws_a, enc_a, recv_a), (ws_b, enc_b, recv_b), (ws_c, enc_c, recv_c) = await asyncio.gather(
                        connect_ws(ua), connect_ws(ub), connect_ws(uc)
                    )
                    try:
                        # Local edge PING -> PONG
                        await ws_a.send(enc_a({"type": "PING"}))
                        pong = await recv_a()
                        self.assertEqual(pong["type"], "PONG")

                        # Encrypted 1v1 Alice -> Bob
                        await ws_a.send(enc_a({
                            "type": "message.plain",
                            "client_mid": "e2e-1",
                            "content": {"send_to": f"U{ub}", "plain": "hello-node-edge"},
                        }))
                        ack = await recv_a()
                        self.assertEqual(ack["type"], "message.ack")
                        self.assertEqual(ack["status"], "sent")
                        msg_b = await recv_b()
                        self.assertEqual(msg_b["type"], "MESSAGE.NEW")
                        self.assertEqual(msg_b["message"]["content"], "hello-node-edge")

                        # Encrypted group fanout Alice -> Group(Alice, Bob, Carol)
                        await ws_a.send(enc_a({
                            "type": "message.plain",
                            "client_mid": "e2e-2",
                            "content": {"send_to": f"G{gid}", "plain": "group-edge-fanout"},
                        }))
                        fb = await recv_b()
                        fc = await recv_c()
                        # Might receive a trailing MESSAGE.NEW for alice or directly group msg
                        if fb.get("type") != "MESSAGE.NEW" or fb["message"]["content"] != "group-edge-fanout":
                            fb = await recv_b()
                        self.assertEqual(fb["message"]["content"], "group-edge-fanout")
                        self.assertEqual(fc["message"]["content"], "group-edge-fanout")

                        # Kick Bob from Core -> Node Edge closes Bob's WS socket!
                        bob_ws = next(iter(ic.connected_clients[ub]))
                        asyncio.run_coroutine_threadsafe(
                            bob_ws.close(code=1008, reason="revoked_test"), core_loop
                        ).result(timeout=3.0)
                        with self.assertRaises(Exception):
                            await asyncio.wait_for(ws_b.recv(), timeout=3.0)

                        # 4. Slow-consumer backpressure: stall a raw TCP WS client (do not read socket)
                        # and push large payloads via Core until Node Edge exceeds --max-write-buffer (8KB).
                        raw_sock = socket.create_connection(("127.0.0.1", edge_ws_port), timeout=3.0)
                        try:
                            raw_sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1024)
                            ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
                            raw_sock.sendall((
                                f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{edge_ws_port}\r\n"
                                f"Upgrade: websocket\r\nConnection: Upgrade\r\n"
                                f"Sec-WebSocket-Key: {ws_key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
                            ).encode("ascii"))
                            raw_sock.recv(4096)  # read 101 upgrade

                            def send_masked_ws(text: str):
                                payload = text.encode("utf-8")
                                mask = os.urandom(4)
                                header = bytearray([0x81])
                                plen = len(payload)
                                if plen < 126:
                                    header.append(0x80 | plen)
                                elif plen <= 0xFFFF:
                                    header.append(0x80 | 126)
                                    header.extend(plen.to_bytes(2, "big"))
                                else:
                                    header.append(0x80 | 127)
                                    header.extend(plen.to_bytes(8, "big"))
                                header.extend(mask)
                                masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
                                raw_sock.sendall(bytes(header) + masked)

                            slow_k = crypto.generate_aes_key()
                            wrapped_k = base64.b64encode(crypto.encrypt(pub_key, slow_k)).decode("ascii")
                            send_masked_ws(json.dumps({"type": "REQ.UPDATE_AES_KEY", "aes_key": wrapped_k}))
                            iv, ct = crypto.aes_encrypt(json.dumps({"type": "AUTH.LOGIN", "uid": ub, "password": "Password123!"}), slow_k)
                            send_masked_ws(json.dumps({"iv": base64.b64encode(iv).decode(), "content": base64.b64encode(ct).decode()}))
                            await asyncio.sleep(0.15)
                            # Now stop reading from raw_sock while bursting big pushes for uid ub
                            big_chunk = "X" * 4096
                            for seq_i in range(40):
                                ic.push_raw(ub, {"type": "NOTICE.FLOOD", "seq": seq_i, "data": big_chunk})
                                await asyncio.sleep(0.005)
                            await asyncio.sleep(0.25)
                            # Core should have evicted the slow client once Edge closed its socket
                            self.assertNotIn(ub, ic.connected_clients)
                        finally:
                            raw_sock.close()
                    finally:
                        await ws_a.close()
                        await ws_b.close()
                        await ws_c.close()

                asyncio.run(ws_scenario())
            finally:
                if edge_proc is not None:
                    edge_proc.terminate()
                    try:
                        edge_proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        edge_proc.kill()
                if http_srv is not None:
                    http_srv.shutdown()
                if core_loop is not None and core_stop is not None:
                    core_loop.call_soon_threadsafe(core_stop.set)
                    core_thread.join(timeout=3.0)
                os.chdir(orig_cwd)
                for db_obj in (udb, fdb, gdb, mdb, ndb, pdb):
                    try:
                        db_obj.close_all()
                    except Exception:
                        pass

    @unittest.skipUnless(os.path.exists(NODE_EXE), "Node.js executable required")
    def test_edge_gateway_10mib_chunked_upload_and_413_and_native_tls(self):
        with tempfile.TemporaryDirectory() as tmp:
            port_api = _free_port()
            port_tcp = _free_port()
            bridge_port = _free_port()
            edge_ws_port = _free_port()
            edge_http_port = _free_port()
            small_edge_http = _free_port()
            small_edge_ws = _free_port()
            tls_edge_http = _free_port()
            tls_edge_ws = _free_port()
            bridge_secret = "issue1-edge-secret-2026"

            res_dir = Path(tmp) / "res" / str(port_api)
            (res_dir / "db").mkdir(parents=True, exist_ok=True)
            (res_dir / "secret").mkdir(parents=True, exist_ok=True)
            (res_dir / "file").mkdir(parents=True, exist_ok=True)

            pri_key, pub_key, pri_pem, pub_pem, _ = crypto.generate_rsa_keys()
            pri_path = res_dir / "secret" / "pri.pem"
            pub_path = res_dir / "secret" / "pub.pem"
            pri_path.write_bytes(pri_pem)
            pub_path.write_bytes(pub_pem)

            # Generate self-signed TLS cert for native Edge TLS test
            tls_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
            now_dt = datetime.datetime.now(datetime.timezone.utc)
            subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])
            cert = (
                x509.CertificateBuilder()
                .subject_name(subject)
                .issuer_name(subject)
                .public_key(tls_key.public_key())
                .serial_number(x509.random_serial_number())
                .not_valid_before(now_dt - datetime.timedelta(minutes=5))
                .not_valid_after(now_dt + datetime.timedelta(days=1))
                .add_extension(
                    x509.SubjectAlternativeName([x509.IPAddress(
                        __import__("ipaddress").ip_address("127.0.0.1")
                    )]),
                    critical=False,
                )
                .sign(tls_key, hashes.SHA256())
            )
            cert_path = res_dir / "secret" / "tls_cert.pem"
            tls_key_path = res_dir / "secret" / "tls_key.pem"
            cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
            tls_key_path.write_bytes(tls_key.private_bytes(
                encoding=serialization.Encoding.PEM,
                format=serialization.PrivateFormat.TraditionalOpenSSL,
                encryption_algorithm=serialization.NoEncryption(),
            ))

            cfg = {
                "server_name": "Issue1Test",
                "transport_encryption_mode": "required",
                "edge_bridge_port": bridge_port,
                "edge_bridge_secret": bridge_secret,
                "max_file_size": 73400320,
                "user_storage_quota": 73400320,
                "max_user_storage_quota": 73400320,
                "ws_msg_rate_limit": 0,
                "ws_auth_rate_limit": 0,
                "rate_limits": {"enabled": False},
            }
            (res_dir / "config.json").write_text(json.dumps(cfg), encoding="utf-8")

            hasher = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
            udb = UserDb(hasher, str(res_dir / "db" / "user.db"), port_api, port_tcp)
            udb.create_user_table()
            udb.create_friend_table()
            fdb = ForumDb(str(res_dir / "db" / "forum.db"), port_api, port_tcp)
            fdb.create_forum_table()
            fildb = FileDb(str(res_dir / "db" / "file.db"), port_api)
            fildb.create_file_db()
            gdb = GroupDb(str(res_dir / "db" / "group.db"), port_api, config_reader=lambda: cfg)
            mdb = MessagesDb(str(res_dir / "db" / "messages.db"), port_api)
            ndb = NotificationsDb(str(res_dir / "db" / "notifications.db"), port_api)
            pdb = PunishmentsDb(str(res_dir / "db" / "punishments.db"), port_api)

            now = time.time()
            udb.user_create("chunk_alice", "Password123!", now, "ca@edge.test")
            ua = udb.username_query("chunk_alice")[0][0]
            jwt_secret = b"issue1-jwt-secret-0123456789abcdef"
            ks = jwt_keys.KeyStore(str(res_dir / "secret"))

            orig_cwd = os.getcwd()
            os.chdir(tmp)
            core_loop = None
            core_ready = threading.Event()
            core_stop = None
            http_srv = None
            procs = []
            try:
                with patch.object(InstantConnect, "_start_cleanup_thread"):
                    ic = InstantConnect(
                        port_api, port_tcp, ndb, udb, mdb, gdb,
                        file_cursor=fildb, jwt_secret=jwt_secret, jwt_key_store=ks,
                        punishments_cursor=pdb,
                    )
                app = web.main(
                    port_api, port_tcp, pub_pem, pri_key, None, udb, fdb, fildb,
                    ndb, mdb, gdb, ic, None,
                    punishments_cursor=pdb, jwt_secret=jwt_secret, jwt_key_store=ks,
                )
                from werkzeug.serving import make_server
                http_srv = make_server("127.0.0.1", port_api, app, threaded=True)
                http_thread = threading.Thread(target=http_srv.serve_forever, daemon=True)
                http_thread.start()

                def run_core():
                    nonlocal core_loop, core_stop
                    core_loop = asyncio.new_event_loop()
                    asyncio.set_event_loop(core_loop)
                    core_stop = asyncio.Event()
                    ic.loop = core_loop

                    async def runner():
                        srv = await ic.start_edge_bridge(bridge_port)
                        core_ready.set()
                        await core_stop.wait()
                        srv.close()
                        await srv.wait_closed()

                    core_loop.run_until_complete(runner())
                    core_loop.close()

                core_thread = threading.Thread(target=run_core, daemon=True)
                core_thread.start()
                self.assertTrue(core_ready.wait(timeout=5.0))

                def spawn_edge(ws_p, http_p, extra_args):
                    p = subprocess.Popen(
                        [
                            NODE_EXE, GATEWAY_JS,
                            "--bind-host", "127.0.0.1",
                            "--ws-port", str(ws_p),
                            "--http-port", str(http_p),
                            "--core-bridge-port", str(bridge_port),
                            "--core-http-port", str(port_api),
                            "--rsa-priv", str(pri_path),
                            "--rsa-pub", str(pub_path),
                            "--bridge-secret", bridge_secret,
                            "--workers", "1",
                        ] + extra_args,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                    )
                    procs.append(p)
                    ready = p.stdout.readline()
                    self.assertIn("GATEWAY_READY", ready, p.stderr.read() if p.poll() is not None else "")
                    return json.loads(ready.split("GATEWAY_READY ", 1)[1])

                # A. Issue #1 regression check: 10 MiB chunk upload (~17.78 MiB encrypted envelope)
                meta_a = spawn_edge(edge_ws_port, edge_http_port, [])
                self.assertGreater(meta_a["maxHttpBody"], 100 * 1024 * 1024)

                raw_10mib = os.urandom(10 * 1024 * 1024)
                expected_sha = hashlib.sha256(raw_10mib).hexdigest()
                aes_k = crypto.generate_aes_key()
                enc_upload = _encrypt_envelope({
                    "uid": ua,
                    "password": "Password123!",
                    "filename": "big10m.bin",
                    "chunk_index": 0,
                    "chunk_total": 1,
                    "chunk_data": base64.b64encode(raw_10mib).decode("ascii"),
                    "expected_hash": expected_sha,
                }, aes_k, pub_key)
                self.assertGreater(len(enc_upload), 16 * 1024 * 1024)

                req = urllib.request.Request(
                    f"http://127.0.0.1:{edge_http_port}/file/chunked_upload",
                    data=enc_upload,
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=20) as r:
                    self.assertEqual(r.status, 200)
                    upload_res = _decrypt_envelope(r.read(), aes_k)
                self.assertTrue(upload_res.get("success"), upload_res)
                self.assertEqual(upload_res.get("hash"), expected_sha)

                # B. Clean 413 handling without TCP reset or ERR_HTTP_HEADERS_SENT
                spawn_edge(small_edge_ws, small_edge_http, ["--max-http-body", "4096"])
                oversize = _encrypt_envelope({"uid": ua, "password": "Password123!", "pad": "A" * 6000}, aes_k, pub_key)
                conn = http.client.HTTPConnection("127.0.0.1", small_edge_http, timeout=5)
                try:
                    conn.request("POST", "/auth/login", body=oversize, headers={"Content-Type": "application/json"})
                    r413 = conn.getresponse()
                    self.assertEqual(r413.status, 413)
                    self.assertEqual(r413.read(), b"Payload Too Large")
                finally:
                    conn.close()

                # Also test chunked transfer encoding exceeding 4096 across multiple chunks
                raw_sock = socket.create_connection(("127.0.0.1", small_edge_http), timeout=5)
                try:
                    raw_sock.sendall(
                        b"POST /auth/login HTTP/1.1\r\n"
                        b"Host: 127.0.0.1\r\n"
                        b"Content-Type: application/json\r\n"
                        b"Transfer-Encoding: chunked\r\n\r\n"
                    )
                    part = b"{\"iv\":\"x\",\"key\":\"y\",\"content\":\"" + b"Z" * 3000 + b"\"}"
                    hdr_hex = f"{len(part):x}\r\n".encode("ascii")
                    # Two chunks (total > 6000 bytes > 4096) triggers aborted + re-entry data event
                    raw_sock.sendall(hdr_hex + part + b"\r\n")
                    raw_sock.sendall(hdr_hex + part + b"\r\n0\r\n\r\n")
                    raw_resp = b""
                    while b"Payload Too Large" not in raw_resp:
                        chunk = raw_sock.recv(4096)
                        if not chunk:
                            break
                        raw_resp += chunk
                    self.assertIn(b"413", raw_resp)
                    self.assertIn(b"Payload Too Large", raw_resp)
                finally:
                    raw_sock.close()

                # Edge worker stays healthy after 413
                with urllib.request.urlopen(f"http://127.0.0.1:{small_edge_http}/get_rsa_pub", timeout=3) as r:
                    self.assertEqual(r.status, 200)

                # C. Native Edge TLS (--tls-cert & --tls-key): HTTPS + HSTS + WSS
                meta_tls = spawn_edge(
                    tls_edge_ws, tls_edge_http,
                    ["--tls-cert", str(cert_path), "--tls-key", str(tls_key_path)],
                )
                self.assertTrue(meta_tls["tls"])
                ssl_ctx = ssl.create_default_context()
                ssl_ctx.check_hostname = False
                ssl_ctx.verify_mode = ssl.CERT_NONE

                with urllib.request.urlopen(
                    f"https://127.0.0.1:{tls_edge_http}/get_rsa_pub", context=ssl_ctx, timeout=3
                ) as r:
                    self.assertEqual(r.status, 200)
                    self.assertIn("max-age=", r.headers.get("Strict-Transport-Security", ""))
                    self.assertEqual(r.read(), pub_pem)

                enc_login = _encrypt_envelope({"uid": ua, "password": "Password123!", "jwt": True}, aes_k, pub_key)
                tls_req = urllib.request.Request(
                    f"https://127.0.0.1:{tls_edge_http}/auth/login",
                    data=enc_login,
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(tls_req, context=ssl_ctx, timeout=5) as r:
                    self.assertEqual(r.status, 200)
                    tls_login = _decrypt_envelope(r.read(), aes_k)
                    self.assertIn("token", tls_login)

                async def test_wss():
                    ws = await websockets.connect(
                        f"wss://127.0.0.1:{tls_edge_ws}", ssl=ssl_ctx, compression=None
                    )
                    try:
                        k = crypto.generate_aes_key()
                        wrapped = base64.b64encode(crypto.encrypt(pub_key, k)).decode("ascii")
                        await ws.send(json.dumps({"type": "REQ.UPDATE_AES_KEY", "aes_key": wrapped}))
                        iv, ct = crypto.aes_encrypt(json.dumps({"type": "AUTH.LOGIN", "uid": ua, "password": "Password123!"}), k)
                        await ws.send(json.dumps({"iv": base64.b64encode(iv).decode(), "content": base64.b64encode(ct).decode()}))
                        env = json.loads(await asyncio.wait_for(ws.recv(), timeout=3))
                        ok = json.loads(crypto.aes_decrypt(base64.b64decode(env["iv"]), base64.b64decode(env["content"]), k))
                        self.assertEqual(ok["type"], "AUTH.LOGIN_SUCCEEDED")

                        iv2, ct2 = crypto.aes_encrypt(json.dumps({"type": "PING"}), k)
                        await ws.send(json.dumps({"iv": base64.b64encode(iv2).decode(), "content": base64.b64encode(ct2).decode()}))
                        env2 = json.loads(await asyncio.wait_for(ws.recv(), timeout=3))
                        pong = json.loads(crypto.aes_decrypt(base64.b64decode(env2["iv"]), base64.b64decode(env2["content"]), k))
                        self.assertEqual(pong["type"], "PONG")
                    finally:
                        await ws.close()

                asyncio.run(test_wss())
            finally:
                for p in procs:
                    p.terminate()
                    try:
                        p.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        p.kill()
                if http_srv is not None:
                    http_srv.shutdown()
                if core_loop is not None and core_stop is not None:
                    core_loop.call_soon_threadsafe(core_stop.set)
                    core_thread.join(timeout=3.0)
                os.chdir(orig_cwd)
                for db_obj in (udb, fdb, fildb, gdb, mdb, ndb, pdb):
                    try:
                        db_obj.close_all()
                    except Exception:
                        pass
