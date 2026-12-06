import json
import os
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from argon2 import PasswordHasher

from db.dialect import MySQLDialect
from db.file import FileDb
from db.forum import ForumDb
from db.notifications import NotificationsDb
from db.user import UserDb
import web


class ForumAndCommunityScaleTests(unittest.TestCase):
    def setUp(self):
        self._tmp = TemporaryDirectory()
        self.tmp = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def test_fts5_trigram_utf8_special_chars_short_fallback_and_sync(self):
        db_path = os.path.join(self.tmp, "forum.db")
        fdb = ForumDb(db_path, 0, 0)
        try:
            fdb.create_forum_table()
            self.assertTrue(fdb._fts5_enabled)
            fid1 = fdb.create_forum("tech_board", 1, "System architecture")
            fid2 = fdb.create_forum("life_board", 1, "Daily chat")

            p1 = fdb.send_post(fid1, 10, "C++ & Python Search", 'Contains "antigravity" and 100% speed')
            p2 = fdb.send_post(fid1, 11, "中文社区测试贴", "高并发即时通讯与论坛架构讨论")
            p3 = fdb.send_post(fid2, 12, "Short AI tag", "Tiny ab query test")
            # Raw SQL insert bypassing send_post should still sync via triggers
            fdb.execute(
                "INSERT INTO contents (fid, pid, title, creater, content, send_time) VALUES (?, ?, ?, ?, ?, ?)",
                (fid1, 999, "raw_sql_post", 13, "searchable raw_needle_token", time.time()),
            )
            fdb.execute("UPDATE forum_id_counters SET next_id = 1000 WHERE kind = 'post'")

            # English substring (>= 3 chars)
            _, posts, total = fdb.search("grav")
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p1)

            # CJK UTF-8 trigram (>= 3 chars)
            _, posts, total = fdb.search("高并发")
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p2)

            # Query plan must drive from contents_fts first (not scan contents N times)
            plan = fdb.query(
                "EXPLAIN QUERY PLAN SELECT c.fid, c.pid FROM contents_fts "
                "CROSS JOIN contents c ON c.pid = contents_fts.rowid "
                "WHERE contents_fts MATCH ? AND c.fid = ?",
                ('"grav"', fid1),
            )
            details = [row[3] for row in plan]
            self.assertTrue(details and "contents_fts" in details[0], f"Unexpected plan: {details}")

            # Special chars (% and _ and quotes)
            _, posts, total = fdb.search('"antigravity"')
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p1)
            _, posts, total = fdb.search("100%")
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p1)

            # Raw SQL trigger visibility
            _, posts, total = fdb.search("raw_needle")
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], 999)

            # < 3 char fallback to LIKE
            _, posts, total = fdb.search("AI", fid=fid2)
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p3)
            _, posts, total = fdb.search("社区", fid=fid1)
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], p2)

            # Delete post removes from FTS index
            fdb.delete_post(fid1, p1)
            _, posts, total = fdb.search("grav")
            self.assertEqual(total, 0)

            # Clean user content removes author's posts from FTS index
            fdb.clean_user_content(11)
            _, posts, total = fdb.search("高并发")
            self.assertEqual(total, 0)
        finally:
            fdb.close_all()

    def test_fts5_rebuilds_when_reopening_legacy_populated_contents(self):
        db_path = os.path.join(self.tmp, "forum_legacy.db")
        fdb = ForumDb(db_path, 0, 0)
        fdb.create_forum_table()
        fid = fdb.create_forum("legacy", 1, "desc")
        pid = fdb.send_post(fid, 1, "Old post", "contains legacy_hidden_keyword")
        # Simulate external FTS wipe / upgrade from older DB without contents_fts
        fdb.execute("DROP TABLE contents_fts")
        fdb.close_all()

        fdb2 = ForumDb(db_path, 0, 0)
        try:
            fdb2.create_forum_table()
            self.assertTrue(fdb2._fts5_enabled)
            _, posts, total = fdb2.search("legacy_hidden_keyword")
            self.assertEqual(total, 1)
            self.assertEqual(posts[0][1], pid)
        finally:
            fdb2.close_all()

    def test_denormalized_comment_summaries_stay_exact_across_add_delete_and_cleanup(self):
        db_path = os.path.join(self.tmp, "comments.db")
        fdb = ForumDb(db_path, 0, 0)
        try:
            fdb.create_forum_table()
            fid = fdb.create_forum("board", 1, "intro")
            pid = fdb.send_post(fid, 1, "Title", "Body")

            self.assertEqual(fdb.comment_summaries(fid, [pid]), {})

            t1 = fdb.add_comment(fid, pid, 20, "first", time_stamp="100.0")
            t2 = fdb.add_comment(fid, pid, 21, "second", time_stamp="200.0")
            t3 = fdb.add_comment(fid, pid, 22, "third", time_stamp="300.0")

            s = fdb.comment_summaries(fid, [pid])[pid]
            self.assertEqual(s["count"], 3)
            self.assertEqual(s["last"]["content"], "third")
            self.assertEqual(s["last"]["uid"], 22)

            # Delete non-latest comment
            fdb.delete_comment(fid, pid, t2)
            s = fdb.comment_summaries(fid, [pid])[pid]
            self.assertEqual(s["count"], 2)
            self.assertEqual(s["last"]["content"], "third")

            # Delete latest comment -> promotes first comment
            fdb.delete_comment(fid, pid, t3)
            s = fdb.comment_summaries(fid, [pid])[pid]
            self.assertEqual(s["count"], 1)
            self.assertEqual(s["last"]["content"], "first")

            # Delete remaining comment via clean_user_content
            fdb.clean_user_content(20)
            self.assertEqual(fdb.comment_summaries(fid, [pid]), {})
        finally:
            fdb.close_all()

    def test_forum_hot_caches_and_role_zero_ttl_for_external(self):
        db_path = os.path.join(self.tmp, "forum_cache.db")
        fdb = ForumDb(db_path, 0, 0)
        try:
            fdb.create_forum_table()
            fid = fdb.create_forum("b", 1, "intro")
            pid = fdb.send_post(fid, 1, "P", "C", attachments=["h1"])
            self.assertIsNone(fdb.get_member_role(fid, 999))
            self.assertIsNone(fdb.get_member_role(fid, 999))
            self.assertEqual(fdb._member_role_cache.stats()["hits"], 1)

            fdb.add_member(fid, 999, role=5)
            self.assertEqual(fdb.get_member_role(fid, 999), 5)

            self.assertTrue(fdb.pin_post(fid, pid))
            self.assertEqual(fdb.get_pinned_pid(fid), pid)
            self.assertEqual(fdb.get_pinned_pid(fid), pid)
            self.assertGreaterEqual(fdb._pinned_cache.stats()["hits"], 1)

            self.assertEqual(len(fdb.get_post_attachments([pid])[pid]), 1)
            self.assertEqual(len(fdb.get_post_attachments([pid])[pid]), 1)
            self.assertGreaterEqual(fdb._attachments_cache.stats()["hits"], 1)
        finally:
            fdb.close_all()

        ext = MySQLDialect()
        with patch.object(ext, "connect", return_value=MagicMock()):
            fdb_ext = ForumDb({"host": "127.0.0.1"}, 0, 0, dialect=ext)
            try:
                self.assertEqual(fdb_ext._member_role_cache.ttl_seconds, 0.0)
                fdb_ext.configure_hot_cache(30.0)
                self.assertEqual(fdb_ext._member_role_cache.ttl_seconds, 0.0)
            finally:
                fdb_ext.close_all()

    def test_notification_unread_cache_and_invalidations(self):
        db_path = os.path.join(self.tmp, "notif.db")
        ndb = NotificationsDb(db_path, 0)
        try:
            e1 = ndb.add_event(7, {"event": "sys.info", "title": "hi", "content": "a"})
            e2 = ndb.add_event(7, {"event": "friend.request", "sender": 99, "title": "fr", "content": "b"})
            self.assertEqual(ndb.unread_count(7), 2)
            self.assertEqual(ndb.unread_count(7), 2)
            self.assertGreaterEqual(ndb.hot_cache_stats()["notifications_unread"]["hits"], 1)

            ndb.mark_read_ids(7, [e1["id"]])
            self.assertEqual(ndb.unread_count(7), 1)

            ndb.add_events([(7, {"event": "sys.ping", "title": "p", "content": "c"})])
            self.assertEqual(ndb.unread_count(7), 2)

            ndb.delete_events_by_sender(7, "friend.request", 99)
            self.assertEqual(ndb.unread_count(7), 1)

            ndb.mark_all_read(7)
            self.assertEqual(ndb.unread_count(7), 0)

            ndb.add_event(7, {"event": "sys.info", "title": "x", "content": "y"})
            self.assertEqual(ndb.unread_count(7), 1)
            ndb.delete_all_events(7)
            self.assertEqual(ndb.unread_count(7), 0)
        finally:
            ndb.close_all()

    def test_user_session_identity_cache_expiry_and_instant_revocation(self):
        db_path = os.path.join(self.tmp, "user.db")
        udb = UserDb(PasswordHasher(), db_path, 0, 0)
        try:
            udb.create_user_table()
            now = time.time()
            self.assertTrue(udb.user_create("alice_test", "Pass1234!", now, "alice@example.com"))
            uid = udb.username_query("alice_test")[0][0]

            def make_sess(jti):
                sid = udb.create_session(uid, "ref-" + jti, now, now + 100.0)
                udb.issue_token(jti, uid, now, now + 100.0)
                return sid

            # 1. Cache hit + dynamic expiration check
            sid1 = make_sess("jti-1")
            res1 = udb.resolve_session_identity(uid, "jti-1", sid1, now=now + 10.0)
            self.assertEqual(res1, ("user", 0))
            res2 = udb.resolve_session_identity(uid, "jti-1", sid1, now=now + 20.0)
            self.assertEqual(res2, ("user", 0))
            self.assertGreaterEqual(udb.hot_cache_stats()["session_identity"]["hits"], 1)
            # Dynamic expires_at rejection even when cached
            self.assertIsNone(udb.resolve_session_identity(uid, "jti-1", sid1, now=now + 150.0))

            # 2. revoke_session invalidates immediately
            sid2 = make_sess("jti-2")
            self.assertEqual(udb.resolve_session_identity(uid, "jti-2", sid2, now=now + 1.0), ("user", 0))
            udb.revoke_session(sid2, uid=uid)
            self.assertIsNone(udb.resolve_session_identity(uid, "jti-2", sid2, now=now + 2.0))

            # 3. delete_token invalidates immediately
            sid3 = make_sess("jti-3")
            self.assertEqual(udb.resolve_session_identity(uid, "jti-3", sid3, now=now + 1.0), ("user", 0))
            udb.delete_token("jti-3", uid)
            self.assertIsNone(udb.resolve_session_identity(uid, "jti-3", sid3, now=now + 2.0))

            # 4. change_auth (ban) invalidates immediately
            sid4 = make_sess("jti-4")
            self.assertEqual(udb.resolve_session_identity(uid, "jti-4", sid4, now=now + 1.0), ("user", 0))
            udb.change_auth(uid, "banned")
            self.assertEqual(udb.resolve_session_identity(uid, "jti-4", sid4, now=now + 2.0), ("banned", 0))

            # 5. bump_auth_version / update_user(password=...) invalidates immediately
            sid5 = make_sess("jti-5")
            self.assertEqual(udb.resolve_session_identity(uid, "jti-5", sid5, now=now + 1.0), ("banned", 0))
            udb.update_user(uid, password="NewPassword99!", stat="user")
            self.assertIsNone(udb.resolve_session_identity(uid, "jti-5", sid5, now=now + 2.0))

            # 6. get_usernames_map batches and caches
            self.assertTrue(udb.user_create("bob_tester", "Pass1234!", now, "bob@example.com"))
            uid2 = udb.username_query("bob_tester")[0][0]
            umap = udb.get_usernames_map([uid, uid2, 99999])
            self.assertEqual(umap, {uid: "alice_test", uid2: "bob_tester"})
            umap2 = udb.get_usernames_map([uid, uid2, 99999])
            self.assertEqual(umap2, {uid: "alice_test", uid2: "bob_tester"})
            self.assertGreaterEqual(udb.hot_cache_stats()["username_map"]["hits"], 3)
        finally:
            udb.close_all()

    def test_file_metadata_hot_cache(self):
        db_path = os.path.join(self.tmp, "file.db")
        fdb = FileDb(db_path, 0)
        try:
            fdb.create_file_db()
            h = "a" * 64
            fdb.register_upload(1, h, "hello.txt", time.time(), size=128, mime_type="txt", extension=".txt")
            m1 = fdb.get_metadata(h, owner_uid=1)
            m2 = fdb.get_metadata(h, owner_uid=1)
            self.assertEqual(m1["file_name"], "hello.txt")
            self.assertEqual(m2["size"], 128)
            self.assertGreaterEqual(fdb.hot_cache_stats()["file_metadata"]["hits"], 1)

            fdb.upsert_media_dimensions(h, 640, 480)
            m3 = fdb.get_metadata(h, owner_uid=1)
            self.assertEqual((m3["width"], m3["height"]), (640, 480))
        finally:
            fdb.close_all()

    def test_cached_get_rsa_pub_and_info_endpoints(self):
        port_api = 19987
        base_dir = Path(self.tmp) / "res" / str(port_api)
        (base_dir / "secret").mkdir(parents=True, exist_ok=True)
        (base_dir / "secret" / "pub.pem").write_bytes(b"-----BEGIN PUBLIC KEY-----\nTEST\n-----END PUBLIC KEY-----\n")
        (base_dir / "config.json").write_text(json.dumps({"server_name": "CommunityTest"}), encoding="utf-8")

        orig_cwd = os.getcwd()
        os.chdir(self.tmp)
        try:
            app = web.main(
                port_api, 19988, None, None, None, None, None, None,
                None, None, SimpleNamespace(), None,
                jwt_secret=b"test-secret-01234567890123456789", jwt_key_store=object(),
            )
            client = app.test_client()
            r1 = client.get("/get_rsa_pub")
            self.assertEqual(r1.status_code, 200)
            self.assertIn(b"BEGIN PUBLIC KEY", r1.data)
            r2 = client.get("/get_rsa_pub")
            self.assertEqual(r2.data, r1.data)
            self.assertIn("max-age=300", r2.headers.get("Cache-Control", ""))

            i1 = client.get("/info")
            self.assertEqual(i1.status_code, 200)
            self.assertIn(b"CommunityTest", i1.data)
            self.assertIn("max-age=2", i1.headers.get("Cache-Control", ""))
        finally:
            os.chdir(orig_cwd)
