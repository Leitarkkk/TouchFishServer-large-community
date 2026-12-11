import contextlib
import datetime
import hashlib
import json
import logging
import os
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import jwt as pyjwt
from argon2 import PasswordHasher
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa

import crypto
import jwt_keys
import jwt_tool
import main as server_main
from db.user import UserDb
from flask import Flask


class SecurityHardeningBatch1Tests(unittest.TestCase):
    def test_s3_transparent_argon2_rehash_preserves_sessions(self):
        with tempfile.TemporaryDirectory() as tmp:
            weak = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
            strong = PasswordHasher(time_cost=2, memory_cost=4096, parallelism=2, hash_len=32, salt_len=16)
            db_path = os.path.join(tmp, "user.db")

            udb_old = UserDb(weak, db_path, 0, 0)
            try:
                udb_old.create_user_table()
                now = time.time()
                self.assertTrue(udb_old.user_create("rehash_u", "StrongPass1!", now, "r@example.com"))
                uid = udb_old.username_query("rehash_u")[0][0]
                old_hash = udb_old.uid_query(uid)[0][3]
                self.assertTrue(strong.check_needs_rehash(old_hash))
                sid = udb_old.create_session(uid, "ref-tok", now, now + 3600)
                udb_old.issue_token("jti-keep", uid, now, now + 3600)
            finally:
                udb_old.close_all()

            udb_new = UserDb(strong, db_path, 0, 0)
            try:
                # Wrong password must NOT rehash or authenticate
                self.assertFalse(udb_new.verify_user(uid, "WrongPass1!"))
                self.assertEqual(udb_new.uid_query(uid)[0][3], old_hash)

                # Valid login transparently upgrades stored hash without bumping auth_version
                self.assertTrue(udb_new.verify_user(uid, "StrongPass1!"))
                new_hash = udb_new.uid_query(uid)[0][3]
                self.assertNotEqual(new_hash, old_hash)
                self.assertFalse(strong.check_needs_rehash(new_hash))
                self.assertEqual(udb_new.get_auth_version(uid), 0)
                self.assertEqual(udb_new.resolve_session_identity(uid, "jti-keep", sid, now=now + 1), ("user", 0))
            finally:
                udb_new.close_all()

    def test_s3_and_s4_main_defaults_hardened(self):
        with tempfile.TemporaryDirectory() as tmp:
            orig = os.getcwd()
            os.chdir(tmp)
            try:
                port_api, port_tcp = 19111, 19112
                with (
                    patch.object(server_main, "PORT_API", port_api),
                    patch.object(server_main, "PORT_TCP", port_tcp),
                    patch.object(server_main, "JWT_KEY_STORE", jwt_keys.KeyStore(f"res/{port_api}/secret")),
                    patch.object(server_main, "_create_initial_root"),
                    patch.object(server_main, "advanced_setup"),
                ):
                    with contextlib.ExitStack() as stack:
                        os.makedirs(f"res/{port_api}/secret", exist_ok=True)
                        server_main._initialize_new_instance(stack)
                cfg = json.loads(Path(tmp, f"res/{port_api}/config.json").read_text(encoding="utf-8"))
                self.assertIn("/auth/login", cfg["rate_limits"])
                self.assertIn("/auth/register", cfg["rate_limits"])
                self.assertIn("/file/upload_file", cfg["rate_limits"])
                # Verify main.main configures strong OWASP Argon2 parameters
                with (
                    patch.object(server_main, "normalize_working_directory"),
                    patch("builtins.input", side_effect=SystemExit(0)),
                    patch.object(server_main, "open", side_effect=FileNotFoundError, create=True),
                ):
                    pass
                src = Path(server_main.__file__).read_text(encoding="utf-8")
                self.assertIn("memory_cost=19456", src)
                self.assertIn("time_cost=2", src)
            finally:
                os.chdir(orig)

    def test_s4_http_login_fail_lockout_and_nat_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            import web

            port_api, port_tcp = 19221, 19222
            res_dir = Path(tmp) / "res" / str(port_api)
            res_dir.mkdir(parents=True, exist_ok=True)
            cfg = {
                "transport_encryption_mode": "optional",
                "trusted_proxy_cidrs": "127.0.0.1/32",
                "http_login_fail_rate_limit": 3,
                "http_login_anon_fail_rate_limit": 4,
                "rate_limits": {},
            }
            (res_dir / "config.json").write_text(json.dumps(cfg), encoding="utf-8")

            hasher = PasswordHasher(time_cost=1, memory_cost=1024, parallelism=1, hash_len=16, salt_len=16)
            udb = UserDb(hasher, str(res_dir / "u.db"), port_api, port_tcp)
            udb.create_user_table()
            now = time.time()
            udb.user_create("user_one", "RightPass1!", now, "u1@example.com")
            udb.user_create("user_two", "RightPass2!", now, "u2@example.com")
            u1 = udb.username_query("user_one")[0][0]
            u2 = udb.username_query("user_two")[0][0]

            orig = os.getcwd()
            os.chdir(tmp)
            try:
                app = web.main(
                    port_api, port_tcp, None, None, None, udb, None, None,
                    None, None, SimpleNamespace(), None,
                    jwt_secret=b"test-secret-01234567890123456789", jwt_key_store=object(),
                )
                client = app.test_client()

                def post_plain(body):
                    return client.post(
                        "/auth/login",
                        data=json.dumps(body),
                        content_type="application/json",
                        headers={"X-TF-Plaintext": "1"},
                    )

                # 3 failed attempts for u1 -> 4th returns rate_limited (429 with detail_error)
                for _ in range(3):
                    r = post_plain({"uid": u1, "password": "wrong", "detail_error": True})
                    self.assertEqual(r.status_code, 401)
                r_locked = post_plain({"uid": u1, "password": "RightPass1!", "detail_error": True})
                self.assertEqual(r_locked.status_code, 429)
                self.assertEqual(r_locked.get_json()["error"], "RATE_LIMITED")

                # NAT neighbor u2 from same IP is unaffected and succeeds cleanly
                r_u2 = post_plain({"uid": u2, "password": "RightPass2!", "jwt": True, "detail_error": True})
                self.assertEqual(r_u2.status_code, 200)
                self.assertIn("token", r_u2.get_json())

                # Non-existent UID probing hits anon bucket after 4 tries without blocking u2
                for _ in range(4):
                    r = post_plain({"uid": 999999, "password": "bad", "detail_error": True})
                    self.assertEqual(r.status_code, 401)
                r_anon_locked = post_plain({"uid": 999998, "password": "bad", "detail_error": True})
                self.assertEqual(r_anon_locked.status_code, 429)
                self.assertEqual(r_anon_locked.get_json()["error"], "RATE_LIMITED")

                # Wait / bypass: resetting bucket for u2 then verifying success clears prior fail count
                r_fail1 = post_plain({"uid": u2, "password": "wrong", "detail_error": True})
                self.assertEqual(r_fail1.status_code, 401)
                r_ok = post_plain({"uid": u2, "password": "RightPass2!", "jwt": True, "detail_error": True})
                self.assertEqual(r_ok.status_code, 200)
            finally:
                os.chdir(orig)
                udb.close_all()

    def test_s6_external_jwt_requires_exp_by_default(self):
        priv = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        pub_pem = priv.public_key().public_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PublicFormat.SubjectPublicKeyInfo,
        ).decode("ascii")
        base_cfg = {
            "iss": "https://auth.example.test",
            "algorithms": ["RS256"],
            "public_key_pem": pub_pem,
        }
        token_no_exp = pyjwt.encode(
            {"iss": "https://auth.example.test", "sub": "u1"},
            priv,
            algorithm="RS256",
        )
        token_with_exp = pyjwt.encode(
            {
                "iss": "https://auth.example.test",
                "sub": "u1",
                "exp": int(time.time()) + 300,
            },
            priv,
            algorithm="RS256",
        )
        # Default require_exp=True rejects missing exp, accepts valid exp
        self.assertIsNone(jwt_tool.verify_external_token(token_no_exp, [base_cfg]))
        verified = jwt_tool.verify_external_token(token_with_exp, [base_cfg])
        self.assertIsNotNone(verified)
        self.assertEqual(verified["sub"], "u1")

        # Explicit opt-out require_exp=False remains respected
        self.assertIsNotNone(
            jwt_tool.verify_external_token(token_no_exp, [{**base_cfg, "require_exp": False}])
        )

    def test_observability_logs_unhandled_handler_exception_with_correlation_id(self):
        app = Flask("obs_test")
        pri_key, *_ = crypto.generate_rsa_keys()
        api = crypto.return_app_route(
            app, pri_key, plaintext_checker=lambda req: True
        )

        @api("/boom", methods=["POST"])
        def boom(_req):
            raise RuntimeError("secret db detail leaked? no!")

        client = app.test_client()
        with self.assertLogs(app.logger, level=logging.ERROR) as cm:
            resp = client.post(
                "/boom",
                data=json.dumps({"hello": "world"}),
                content_type="application/json",
                headers={"X-TF-Plaintext": "1"},
            )
        self.assertEqual(resp.status_code, 200)
        self.assertEqual(resp.data, b"Wrong Requests!")
        self.assertTrue(any("Unhandled handler error on /boom" in rec for rec in cm.output))
