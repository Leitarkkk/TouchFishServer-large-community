import concurrent.futures
import os
import threading
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from db.dialect import SQLiteDialect
from db.messages import FileReferenceUnavailable, MessagesDb


class MessagesGroupCommitTests(unittest.TestCase):
    def setUp(self):
        self._tmp = TemporaryDirectory()
        self.db_path = os.path.join(self._tmp.name, "messages.db")
        self.db = MessagesDb(self.db_path, 0)

    def tearDown(self):
        self.db.close_all()
        self._tmp.cleanup()

    def test_sqlite_pragmas_applied(self):
        self.assertIsInstance(self.db.dialect, SQLiteDialect)
        mode = self.db.query("PRAGMA journal_mode")[0][0]
        sync = self.db.query("PRAGMA synchronous")[0][0]
        temp_store = self.db.query("PRAGMA temp_store")[0][0]
        cache_size = self.db.query("PRAGMA cache_size")[0][0]
        auto_ckpt = self.db.query("PRAGMA wal_autocheckpoint")[0][0]
        self.assertEqual(str(mode).lower(), "wal")
        self.assertEqual(int(sync), 1)
        self.assertEqual(int(temp_store), 2)
        self.assertEqual(int(cache_size), -32768)
        self.assertEqual(int(auto_ckpt), 0)

    def test_concurrent_group_commit_monotonic_sequences_and_durability(self):
        threads = 24
        per_thread = 40
        barrier = threading.Barrier(threads)

        def worker(tid):
            barrier.wait()
            results = []
            # Mix direct rooms (shared across threads) and group room
            for i in range(per_thread):
                if i % 3 == 0:
                    res = self.db.add_message(1, 2, f"g-{tid}-{i}", group_id=99)
                else:
                    peer = 10 + (tid % 4)
                    res = self.db.add_message(1, peer, f"p-{tid}-{i}")
                results.append(res)
            return results

        all_res = []
        with concurrent.futures.ThreadPoolExecutor(max_workers=threads) as ex:
            for r in ex.map(worker, range(threads)):
                all_res.extend(r)

        mids = [r["mid"] for r in all_res]
        self.assertEqual(len(mids), threads * per_thread)
        self.assertEqual(len(set(mids)), len(mids))

        by_room = {}
        for r in all_res:
            by_room.setdefault(r["room_key"], []).append(r["room_seq"])
        for rk, seqs in by_room.items():
            seqs.sort()
            self.assertEqual(seqs, list(range(1, len(seqs) + 1)), f"gap or dup in {rk}")

    def test_fault_isolation_for_duplicate_client_mid_and_file_failure(self):
        existing = self.db.add_message(5, 6, "seed", client_mid="dup-existing")
        removed = []

        def add_ref(file_hash, kind, mid, uid):
            if file_hash == "missing_hash":
                return False
            return True

        def rm_ref(file_hash, kind, mid):
            removed.append((file_hash, kind, mid))

        threads = 16
        barrier = threading.Barrier(threads)

        def worker(tid):
            barrier.wait()
            if tid == 0:
                return ("dup_existing", self.db.add_message(5, 6, "retry", client_mid="dup-existing"))
            if tid in (1, 2):
                return ("dup_batch", self.db.add_message(5, 6, "same", client_mid="batch-shared-cmid"))
            if tid == 3:
                try:
                    self.db.add_message(
                        5, 6, "badfile", content_type="file", file_hash="missing_hash",
                        add_file_reference=add_ref, remove_file_reference=rm_ref,
                    )
                    return ("file_fail", "unexpected_ok")
                except FileReferenceUnavailable:
                    return ("file_fail", "rejected")
            return ("ok", self.db.add_message(
                5, 6, f"good-{tid}", content_type="file", file_hash="valid_hash",
                add_file_reference=add_ref, remove_file_reference=rm_ref,
            ))

        with concurrent.futures.ThreadPoolExecutor(max_workers=threads) as ex:
            results = list(ex.map(worker, range(threads)))

        dups = [r for k, r in results if k == "dup_existing"]
        self.assertEqual(dups[0], {"mid": existing["mid"], "duplicate": True})

        batch_dups = [r for k, r in results if k == "dup_batch"]
        self.assertEqual(len([r for r in batch_dups if r.get("duplicate")]), 1)
        self.assertEqual(len([r for r in batch_dups if not r.get("duplicate")]), 1)

        file_fails = [r for k, r in results if k == "file_fail"]
        self.assertEqual(file_fails, ["rejected"])

        oks = [r for k, r in results if k == "ok"]
        self.assertEqual(len(oks), 12)
        for item in oks:
            self.assertIn("mid", item)
            self.assertFalse(item.get("duplicate"))
        self.assertEqual(removed, [])
        # Total committed rows in U5U6: 1 (seed) + 1 (batch-shared) + 12 (ok) = 14
        hist = self.db.query_history(5, 6, limit=50)
        self.assertEqual(len(hist), 14)

    def test_wall_checkpoint_thread_stops_cleanly_on_close_all(self):
        wal_path = Path(self.db_path + "-wal")
        self.assertTrue(self.db._wal_thread is not None)
        self.db.add_message(1, 2, "hello")
        self.db.close_all()
        self.assertFalse(self.db._wal_thread.is_alive())
        # Directory cleanup in tearDown succeeds cleanly without locked file handles.
        _ = wal_path.exists()

    def test_rapid_multi_wave_leader_handoff_has_zero_dropped_requests(self):
        threads = 16
        waves = 150
        barrier = threading.Barrier(threads)

        def wave_worker(tid):
            out = []
            for w in range(waves):
                barrier.wait()
                res = self.db.add_message(1, 200 + (tid % 2), f"wave-{w}-{tid}")
                out.append(res)
            return out

        all_res = []
        with concurrent.futures.ThreadPoolExecutor(max_workers=threads) as ex:
            for r in ex.map(wave_worker, range(threads)):
                all_res.extend(r)

        self.assertEqual(len(all_res), threads * waves)
        self.assertEqual(len({r["mid"] for r in all_res}), threads * waves)
