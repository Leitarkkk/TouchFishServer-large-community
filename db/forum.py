from db.dialect import SQLiteDialect
from db.tool import Db
from hot_cache import HotCache, default_ttl_for_dialect
from time import time
import os
from json_store import read_json


# 单条 SQL 的占位符数量上限
_COMMENT_QUERY_BATCH = 500


def comments_path(port_api : int):
    return "res/{}/forum/comments.json".format(port_api)


class ForumDb(Db):
    def __init__(self, path : str, port_api : int, port_tcp : int, dialect=None):
        super().__init__(path, port_api, port_tcp, dialect=dialect)
        ttl_meta = default_ttl_for_dialect(self.dialect, external_enabled=True)
        ttl_rel = default_ttl_for_dialect(self.dialect, external_enabled=False)
        self._forum_meta_cache = HotCache(max_entries=5000, ttl_seconds=ttl_meta)
        self._pinned_cache = HotCache(max_entries=5000, ttl_seconds=ttl_meta)
        self._member_role_cache = HotCache(max_entries=50000, ttl_seconds=ttl_rel)
        self._post_detail_cache = HotCache(max_entries=20000, ttl_seconds=ttl_meta)
        self._attachments_cache = HotCache(max_entries=20000, ttl_seconds=ttl_meta)
        self._fts5_enabled = False

    def configure_hot_cache(self, ttl_seconds: float) -> None:
        self._forum_meta_cache.configure(ttl_seconds=ttl_seconds)
        self._pinned_cache.configure(ttl_seconds=ttl_seconds)
        self._post_detail_cache.configure(ttl_seconds=ttl_seconds)
        self._attachments_cache.configure(ttl_seconds=ttl_seconds)
        if isinstance(self.dialect, SQLiteDialect):
            self._member_role_cache.configure(ttl_seconds=ttl_seconds)
        else:
            self._member_role_cache.configure(ttl_seconds=0.0)

    def hot_cache_stats(self) -> dict:
        return {
            "forum_meta": self._forum_meta_cache.stats(),
            "pinned_post": self._pinned_cache.stats(),
            "member_role": self._member_role_cache.stats(),
            "post_detail": self._post_detail_cache.stats(),
            "post_attachments": self._attachments_cache.stats(),
        }

    def _invalidate_all_caches(self):
        self._forum_meta_cache.clear()
        self._pinned_cache.clear()
        self._member_role_cache.clear()
        self._post_detail_cache.clear()
        self._attachments_cache.clear()
    
    def create_forum_table(self):
        cmd = """
    CREATE TABLE IF NOT EXISTS forums (
        fid INTEGER UNIQUE NOT NULL,
        forumname TEXT NOT NULL,
        creater INTEGER,
        create_time REAL,
        introduction TEXT,
        post_num INTEGER,
        pinned_pid INTEGER DEFAULT NULL
    )
    """
        cmd2 = """
    CREATE TABLE IF NOT EXISTS contents (
        fid INTEGER NOT NULL,
        pid INTEGER UNIQUE NOT NULL,
        title TEXT,
        creater INTEGER NOT NULL,
        content TEXT,
        send_time REAL
    )
    """
        self.execute(cmd)
        self.execute(cmd2)
        # 版块帖子列表按 (fid, pid) 游标分页
        self.execute(
            "CREATE INDEX IF NOT EXISTS idx_contents_fid ON contents(fid, pid)")
        for idx_sql in (
            "CREATE INDEX IF NOT EXISTS idx_contents_fid_send ON contents(fid, send_time DESC)",
            "CREATE INDEX IF NOT EXISTS idx_contents_send ON contents(send_time DESC)",
            "CREATE INDEX IF NOT EXISTS idx_contents_creater ON contents(creater, fid)",
        ):
            try:
                self.execute(idx_sql)
            except Exception:
                pass
        self.execute("""
    CREATE TABLE IF NOT EXISTS post_attachments (
        pid INTEGER NOT NULL,
        position INTEGER NOT NULL,
        file_hash TEXT NOT NULL,
        display_name TEXT,
        PRIMARY KEY (pid, position),
        UNIQUE (pid, file_hash)
    )
    """)
        self.execute("CREATE INDEX IF NOT EXISTS idx_post_attachments_hash ON post_attachments(file_hash)")
        try:
            self.execute("ALTER TABLE post_attachments ADD COLUMN display_name TEXT")
        except Exception:
            pass
        try:
            self.execute("ALTER TABLE forums ADD COLUMN pinned_pid INTEGER DEFAULT NULL")
        except Exception:
            pass
        self.execute("""
    CREATE TABLE IF NOT EXISTS forum_members (
        fid INTEGER NOT NULL,
        uid INTEGER NOT NULL,
        role INTEGER DEFAULT 0,
        join_time REAL,
        PRIMARY KEY (fid, uid)
    )
    """)
        self.execute("""
            CREATE TABLE IF NOT EXISTS forum_id_counters (
                kind TEXT PRIMARY KEY,
                next_id INTEGER NOT NULL
            )
        """)
        self._seed_id_counter("forum", "fid", "forums")
        self._seed_id_counter("post", "pid", "contents")
        self.execute(
            "UPDATE forums SET pinned_pid = NULL WHERE pinned_pid IS NOT NULL "
            "AND NOT EXISTS (SELECT 1 FROM contents "
            "WHERE contents.fid = forums.fid AND contents.pid = forums.pinned_pid)")
        self._create_comments_table()
        self._migrate_comments_json()
        self._setup_comment_stats()
        self._setup_fts5()

    def _create_comments_table(self):
        self.execute("""
    CREATE TABLE IF NOT EXISTS post_comments (
        fid INTEGER NOT NULL,
        pid INTEGER NOT NULL,
        time_stamp TEXT NOT NULL,
        created_at REAL NOT NULL,
        uid INTEGER NOT NULL,
        content TEXT NOT NULL,
        PRIMARY KEY (pid, time_stamp)
    )
    """)
        self.execute(
            "CREATE INDEX IF NOT EXISTS idx_post_comments_pid "
            "ON post_comments(pid, created_at)")
        self.execute(
            "CREATE INDEX IF NOT EXISTS idx_post_comments_uid "
            "ON post_comments(uid)")

    def _setup_comment_stats(self):
        self.execute("""
    CREATE TABLE IF NOT EXISTS post_comment_stats (
        pid INTEGER PRIMARY KEY,
        fid INTEGER NOT NULL,
        comment_count INTEGER NOT NULL DEFAULT 0,
        last_uid INTEGER,
        last_content TEXT,
        last_ts TEXT,
        last_at REAL
    )
    """)
        try:
            self.execute(
                "CREATE INDEX IF NOT EXISTS idx_post_comment_stats_fid_pid "
                "ON post_comment_stats(fid, pid)"
            )
        except Exception:
            pass
        self._backfill_comment_stats()

    def _backfill_comment_stats(self):
        with self.lock:
            def operation():
                row = self.cursor.execute(
                    "SELECT COUNT(DISTINCT pid) FROM post_comments"
                ).fetchone()
                comment_pids = int(row[0] or 0) if row else 0
                if comment_pids == 0:
                    self.conn.commit()
                    return
                stat_row = self.cursor.execute(
                    "SELECT COUNT(*) FROM post_comment_stats WHERE comment_count > 0"
                ).fetchone()
                stat_pids = int(stat_row[0] or 0) if stat_row else 0
                if stat_pids >= comment_pids:
                    self.conn.commit()
                    return
                self.cursor.execute("DELETE FROM post_comment_stats")
                rows = self.cursor.execute(
                    "SELECT fid, pid, COUNT(*), MAX(created_at) FROM post_comments GROUP BY fid, pid"
                ).fetchall()
                for fid_val, pid_val, cnt, max_at in rows:
                    latest = self.cursor.execute(
                        "SELECT uid, content, time_stamp, created_at FROM post_comments "
                        "WHERE fid = ? AND pid = ? ORDER BY created_at DESC, time_stamp DESC LIMIT 1",
                        (fid_val, pid_val),
                    ).fetchone()
                    if latest:
                        self.cursor.execute(
                            "INSERT INTO post_comment_stats "
                            "(pid, fid, comment_count, last_uid, last_content, last_ts, last_at) "
                            "VALUES (?, ?, ?, ?, ?, ?, ?)",
                            (pid_val, fid_val, int(cnt), latest[0], latest[1], latest[2], latest[3]),
                        )
                self.conn.commit()
            self._execute_with_retry(operation)

    def _refresh_post_comment_stat_locked(self, fid: int, pid: int) -> None:
        row = self.cursor.execute(
            "SELECT COUNT(*) FROM post_comments WHERE fid = ? AND pid = ?",
            (int(fid), int(pid)),
        ).fetchone()
        cnt = int(row[0] or 0) if row else 0
        if cnt <= 0:
            self.cursor.execute("DELETE FROM post_comment_stats WHERE pid = ?", (int(pid),))
            return
        latest = self.cursor.execute(
            "SELECT uid, content, time_stamp, created_at FROM post_comments "
            "WHERE fid = ? AND pid = ? ORDER BY created_at DESC, time_stamp DESC LIMIT 1",
            (int(fid), int(pid)),
        ).fetchone()
        if latest:
            self.cursor.execute(
                "INSERT INTO post_comment_stats "
                "(pid, fid, comment_count, last_uid, last_content, last_ts, last_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(pid) DO UPDATE SET "
                "fid = excluded.fid, comment_count = excluded.comment_count, "
                "last_uid = excluded.last_uid, last_content = excluded.last_content, "
                "last_ts = excluded.last_ts, last_at = excluded.last_at",
                (int(pid), int(fid), cnt, latest[0], latest[1], latest[2], latest[3]),
            )

    def _setup_fts5(self):
        if not isinstance(self.dialect, SQLiteDialect):
            self._fts5_enabled = False
            return
        try:
            self.execute(
                "CREATE VIRTUAL TABLE IF NOT EXISTS contents_fts USING fts5("
                "title, content, content='contents', content_rowid='pid', tokenize='trigram')"
            )
            self.execute(
                "CREATE TRIGGER IF NOT EXISTS contents_ai AFTER INSERT ON contents BEGIN "
                "INSERT INTO contents_fts(rowid, title, content) VALUES (new.pid, new.title, new.content); END"
            )
            self.execute(
                "CREATE TRIGGER IF NOT EXISTS contents_ad AFTER DELETE ON contents BEGIN "
                "INSERT INTO contents_fts(contents_fts, rowid, title, content) VALUES ('delete', old.pid, old.title, old.content); END"
            )
            self.execute(
                "CREATE TRIGGER IF NOT EXISTS contents_au AFTER UPDATE OF title, content ON contents BEGIN "
                "INSERT INTO contents_fts(contents_fts, rowid, title, content) VALUES ('delete', old.pid, old.title, old.content); "
                "INSERT INTO contents_fts(rowid, title, content) VALUES (new.pid, new.title, new.content); END"
            )
            total_posts = self.query("SELECT COUNT(*) FROM contents")[0][0]
            indexed_docs = self.query("SELECT COUNT(*) FROM contents_fts_docsize")[0][0]
            if int(total_posts or 0) != int(indexed_docs or 0):
                self.execute("INSERT INTO contents_fts(contents_fts) VALUES ('rebuild')")
            self._fts5_enabled = True
        except Exception:
            self._fts5_enabled = False

    def rebuild_fts(self):
        if self._fts5_enabled:
            self.execute("INSERT INTO contents_fts(contents_fts) VALUES ('rebuild')")

    def _migrate_comments_json(self):
        """
        旧版 comments.json 导入 post_comments
        """
        path = comments_path(self.api_pt)
        if not os.path.exists(path):
            return
        try:
            data = read_json(path)
        except Exception as e:
            print("[WARN] comments.json 读取失败，暂不迁移: {}".format(e))
            return
        if not isinstance(data, dict):
            print("[WARN] comments.json 格式无效，保留原文件")
            return
        rows = []
        for fid_key, posts in data.items():
            if not isinstance(posts, dict):
                continue
            for pid_key, thread in posts.items():
                if not isinstance(thread, dict):
                    continue
                for time_stamp, entry in thread.items():
                    if not (isinstance(entry, list) and len(entry) >= 2):
                        continue
                    try:
                        fid_value = int(fid_key)
                        pid_value = int(pid_key)
                        created_at = float(time_stamp)
                        uid = int(entry[0])
                    except (TypeError, ValueError, OverflowError):
                        continue
                    rows.append((
                        fid_value, pid_value, str(time_stamp), created_at,
                        uid, str(entry[1]),
                    ))
        if rows:
            try:
                self.update(
                    "INSERT OR IGNORE INTO post_comments "
                    "(fid, pid, time_stamp, created_at, uid, content) "
                    "VALUES (?, ?, ?, ?, ?, ?)",
                    rows,
                )
            except Exception as e:
                print("[WARN] comments.json 迁移失败，保留原文件: {}".format(e))
                return
        try:
            os.replace(path, path + ".migrated")
        except OSError:
            pass

    def add_comment(self, fid, pid, uid, content, time_stamp=None):
        created_at = time()
        time_stamp = str(created_at) if time_stamp is None else str(time_stamp)

        def insert_comment():
            with self.lock:
                self.cursor.execute(
                    "INSERT INTO post_comments "
                    "(fid, pid, time_stamp, created_at, uid, content) "
                    "SELECT fid, pid, ?, ?, ?, ? FROM contents WHERE fid = ? AND pid = ?",
                    (time_stamp, created_at, int(uid), str(content), int(fid), int(pid)),
                )
                created = self.cursor.rowcount > 0
                if created:
                    existing = self.cursor.execute(
                        "SELECT comment_count, last_at, last_ts FROM post_comment_stats WHERE pid = ?",
                        (int(pid),),
                    ).fetchone()
                    if existing is None:
                        self._refresh_post_comment_stat_locked(int(fid), int(pid))
                    else:
                        new_count = int(existing[0] or 0) + 1
                        prev_at = float(existing[1] or 0.0)
                        prev_ts = str(existing[2] or "")
                        if (created_at, time_stamp) >= (prev_at, prev_ts):
                            self.cursor.execute(
                                "UPDATE post_comment_stats SET fid = ?, comment_count = ?, "
                                "last_uid = ?, last_content = ?, last_ts = ?, last_at = ? WHERE pid = ?",
                                (int(fid), new_count, int(uid), str(content), time_stamp, created_at, int(pid)),
                            )
                        else:
                            self.cursor.execute(
                                "UPDATE post_comment_stats SET comment_count = ? WHERE pid = ?",
                                (new_count, int(pid)),
                            )
                self.conn.commit()
                return time_stamp if created else None

        try:
            return self._execute_with_retry(insert_comment)
        except self.dialect.IntegrityError:
            return None

    def get_comments(self, fid, pid, limit=None, offset=0):
        sql = ("SELECT time_stamp, uid, content FROM post_comments "
               "WHERE fid = ? AND pid = ? ORDER BY created_at ASC, time_stamp ASC")
        params = [int(fid), int(pid)]
        if limit is not None:
            sql += " LIMIT ? OFFSET ?"
            params.extend([int(limit), max(int(offset), 0)])
        return self.query(sql, tuple(params))

    def delete_comment(self, fid, pid, time_stamp, can_delete=None):
        """删除一条评论
        """
        time_stamp = str(time_stamp)

        def operation():
            with self.lock:
                self.cursor.execute(
                    "SELECT uid FROM post_comments "
                    "WHERE fid = ? AND pid = ? AND time_stamp = ?",
                    (int(fid), int(pid), time_stamp),
                )
                row = self.cursor.fetchone()
                if row is None:
                    self.conn.commit()
                    return None
                creator = row[0]
                if can_delete is not None and not can_delete(creator):
                    self.conn.commit()
                    return None
                self.cursor.execute(
                    "DELETE FROM post_comments "
                    "WHERE fid = ? AND pid = ? AND time_stamp = ?",
                    (int(fid), int(pid), time_stamp),
                )
                if self.cursor.rowcount > 0:
                    stat = self.cursor.execute(
                        "SELECT comment_count, last_ts FROM post_comment_stats WHERE pid = ?",
                        (int(pid),),
                    ).fetchone()
                    if stat is None or int(stat[0] or 0) <= 1 or str(stat[1] or "") == time_stamp:
                        self._refresh_post_comment_stat_locked(int(fid), int(pid))
                    else:
                        self.cursor.execute(
                            "UPDATE post_comment_stats SET comment_count = comment_count - 1 WHERE pid = ?",
                            (int(pid),),
                        )
                self.conn.commit()
                return creator

        return self._execute_with_retry(operation)

    def comment_summaries(self, fid, pids):
        """批量返回每个帖子的评论数 + 最后一条评论。"""
        pids = sorted({int(pid) for pid in pids})
        if not pids:
            return {}
        summaries = {}
        missing = []
        for start in range(0, len(pids), _COMMENT_QUERY_BATCH):
            batch = pids[start:start + _COMMENT_QUERY_BATCH]
            placeholders = ",".join("?" * len(batch))
            rows = self.query(
                """SELECT pid, comment_count, last_uid, last_content, last_ts
                     FROM post_comment_stats
                    WHERE fid = ? AND pid IN ({}) AND comment_count > 0""".format(placeholders),
                tuple([int(fid)] + batch),
            )
            found_in_batch = set()
            for pid, total, uid, content, time_stamp in rows:
                found_in_batch.add(int(pid))
                summaries[int(pid)] = {
                    "count": int(total),
                    "last": {
                        "time_stamp": time_stamp,
                        "uid": uid,
                        "content": content,
                    },
                }
            # Fallback for any post_comments inserted directly bypassing add_comment()
            if len(found_in_batch) < len(batch):
                missing.extend(pid for pid in batch if pid not in found_in_batch)
        for start in range(0, len(missing), _COMMENT_QUERY_BATCH):
            batch = missing[start:start + _COMMENT_QUERY_BATCH]
            placeholders = ",".join("?" * len(batch))
            rows = self.query(
                """SELECT c.pid, c.uid, c.content, c.time_stamp,
                          (SELECT COUNT(*) FROM post_comments t
                            WHERE t.fid = c.fid AND t.pid = c.pid) AS total
                     FROM post_comments c
                    WHERE c.fid = ? AND c.pid IN ({})
                      AND c.created_at = (
                        SELECT MAX(t2.created_at) FROM post_comments t2
                         WHERE t2.fid = c.fid AND t2.pid = c.pid)
                    ORDER BY c.created_at DESC, c.time_stamp DESC""".format(placeholders),
                tuple([int(fid)] + batch),
            )
            for pid, uid, content, time_stamp, total in rows:
                if pid in summaries:
                    continue
                summaries[pid] = {
                    "count": int(total),
                    "last": {
                        "time_stamp": time_stamp,
                        "uid": uid,
                        "content": content,
                    },
                }
        return summaries

    def _next_id_locked(self, kind):
        self.cursor.execute(
            "UPDATE forum_id_counters SET next_id = next_id + 1 WHERE kind = ?", (kind,))
        self.cursor.execute("SELECT next_id FROM forum_id_counters WHERE kind = ?", (kind,))
        return self.cursor.fetchone()[0] - 1

    def _seed_id_counter(self, kind, column, table):
        next_id = self.query(f"SELECT COALESCE(MAX({column}), -1) + 1 FROM {table}")[0][0]
        self.execute("INSERT OR IGNORE INTO forum_id_counters (kind, next_id) VALUES (?, ?)",
                     (kind, next_id))
        self.execute("UPDATE forum_id_counters SET next_id = ? WHERE kind = ? AND next_id < ?",
                     (next_id, kind, next_id))

    def create_forum(self, forumname, creater : int, introduction):
        """
        创建论坛
        
        :param forumname: 论坛名
        :param creater: 创建者（uid）
        :param introduction: 论坛简介
        """
        def insert_forum():
            fid = self._next_id_locked("forum")
            self.cursor.execute(
                "INSERT INTO forums (fid, forumname, creater, create_time, introduction, post_num) VALUES (?, ?, ?, ?, ?, 0)",
                (fid, forumname, creater, time(), introduction)
            )
            self.cursor.execute(
                "INSERT INTO forum_members (fid, uid, role, join_time) VALUES (?, ?, 100, ?)",
                (fid, creater, time())
            )
            self.conn.commit()
            return fid

        with self.lock:
            fid = self._execute_with_retry(insert_forum)
        self._forum_meta_cache.invalidate(fid)
        self._member_role_cache.invalidate((int(fid), int(creater)))
        return fid
    
    @staticmethod
    def _escape_like(value) -> str:
        """通配符转义"""
        return (str(value).replace("\\", "\\\\")
                .replace("%", "\\%").replace("_", "\\_"))

    def query_forum_fid(self, fid):
        key = int(fid)
        found, cached, token = self._forum_meta_cache.get_with_epoch(key)
        if found:
            return list(cached)
        rows = tuple(self.query("SELECT * FROM forums WHERE fid = ?", (key,)))
        self._forum_meta_cache.put_if_fresh(key, rows, token)
        return list(rows)
    
    def query_forum_forumname(self, forumname):
        return self.query(
            "SELECT * FROM forums WHERE forumname LIKE ? ESCAPE '\\'",
            ('%' + self._escape_like(forumname) + '%',))
    
    def query_forum_creater(self, creater : int):
        return self.query("SELECT * FROM forums WHERE creater = ?", (creater,))
    
    def query_post_pid(self, fid : int, pid : int):
        key = (int(fid), int(pid))
        found, cached, token = self._post_detail_cache.get_with_epoch(key)
        if found:
            return list(cached)
        rows = tuple(self.query("SELECT * FROM contents WHERE pid = ? and fid = ?", (key[1], key[0])))
        self._post_detail_cache.put_if_fresh(key, rows, token)
        return list(rows)
    
    def query_post_title(self, fid : int, title : str):
        return self.query(
            "SELECT * FROM contents WHERE fid = ? and title LIKE ? ESCAPE '\\'",
            (fid, '%' + self._escape_like(title) + '%'))
    
    def query_post_content(self, fid : int, content : str):
        return self.query(
            "SELECT * FROM contents WHERE fid = ? and content LIKE ? ESCAPE '\\'",
            (fid, '%' + self._escape_like(content) + '%'))
    
    def query_post_sender(self, fid : int, sender : int):
        return self.query("SELECT * FROM contents WHERE fid = ? and creater = ?", (fid, sender, ))
    
    def query_all_post(self, fid):
        return self.query("SELECT * FROM contents WHERE fid = ?", (fid, ))

    def query_posts_page(self, fid, before_pid=None, limit=None):
        """按 pid 游标分页
        """
        where = "fid = ?"
        params = [fid]
        if before_pid is not None:
            where += " AND pid < ?"
            params.append(int(before_pid))
        columns = "SELECT fid, pid, title, creater, content, send_time FROM contents"
        if limit is None:
            rows = self.query(
                "{} WHERE {} ORDER BY pid ASC".format(columns, where),
                tuple(params),
            )
            return rows, False
        params.append(int(limit) + 1)
        rows = self.query(
            "{} WHERE {} ORDER BY pid DESC LIMIT ?".format(columns, where),
            tuple(params),
        )
        has_more = len(rows) > limit
        rows = rows[:limit]
        rows.reverse()
        return rows, has_more
    
    def query_all_forums(self):
        return self.query("SELECT * FROM forums ORDER BY post_num DESC")

    def get_file_reference_rows(self, fid=None, cleanup_uid=None, pid=None):
        where = []
        params = []
        if fid is not None:
            where.append("c.fid = ?")
            params.append(fid)
        if cleanup_uid is not None:
            where.append("(f.creater = ? OR c.creater = ?)")
            params.extend([cleanup_uid, cleanup_uid])
        if pid is not None:
            where.append("c.pid = ?")
            params.append(pid)
        suffix = " WHERE " + " AND ".join(where) if where else ""
        return [
            (row[0], "forum_post", "{}:{}".format(row[1], row[2]), row[3])
            for row in self.query(
                """SELECT a.file_hash, c.fid, c.pid, c.creater
                   FROM post_attachments a
                   JOIN contents c ON c.pid = a.pid
                   JOIN forums f ON f.fid = c.fid""" + suffix,
                tuple(params),
            )
        ]

    def _search_posts_fts(self, query_text: str, fid, offset: int, limit: int):
        fts_query = '"' + query_text.replace('"', '""') + '"'
        where = "contents_fts MATCH ?"
        params = [fts_query]
        if fid is not None:
            where += " AND c.fid = ?"
            params.append(fid)
        base = "FROM contents_fts CROSS JOIN contents c ON c.pid = contents_fts.rowid WHERE " + where
        total = self.query("SELECT COUNT(*) " + base, tuple(params))[0][0]
        posts = self.query(
            "SELECT c.fid, c.pid, c.title, c.creater, c.content, c.send_time "
            + base + " ORDER BY c.send_time DESC LIMIT ? OFFSET ?",
            tuple(params + [limit, offset]),
        )
        return posts, total

    def search(self, query_text: str, fid=None, offset: int = 0, limit: int = 30):
        """搜索功能（xsfx requestd）"""
        escaped = "%{}%".format(query_text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_"))
        forum_rows = self.query(
            "SELECT fid, forumname, introduction, post_num FROM forums WHERE forumname LIKE ? ESCAPE '\\' OR introduction LIKE ? ESCAPE '\\' ORDER BY post_num DESC LIMIT ? OFFSET ?",
            (escaped, escaped, limit, offset),
        ) if fid is None else []
        if self._fts5_enabled and len(query_text) >= 3 and len(query_text.strip()) >= 3:
            try:
                posts, total = self._search_posts_fts(query_text, fid, offset, limit)
                return forum_rows, posts, total
            except Exception:
                pass
        where = "(title LIKE ? ESCAPE '\\' OR content LIKE ? ESCAPE '\\')"
        params = [escaped, escaped]
        if fid is not None:
            where += " AND fid = ?"
            params.append(fid)
        total = self.query("SELECT COUNT(*) FROM contents WHERE " + where, tuple(params))[0][0]
        posts = self.query(
            "SELECT fid, pid, title, creater, content, send_time FROM contents WHERE " + where + " ORDER BY send_time DESC LIMIT ? OFFSET ?",
            tuple(params + [limit, offset]),
        )
        return forum_rows, posts, total

    def send_post(self, fid : int, sender : int, title : str, content : str, attachments=None):
        if len(title) > 30:
            return False
        attachments = list(attachments or [])
        def insert_post():
            self.cursor.execute("UPDATE forums SET post_num = COALESCE(post_num, 0) + 1 WHERE fid = ?", (fid,))
            if self.cursor.rowcount == 0:
                self.conn.commit()
                return False
            pid = self._next_id_locked("post")
            self.cursor.execute(
                "INSERT INTO contents (fid, pid, title, creater, content, send_time) VALUES (?, ?, ?, ?, ?, ?)",
                (fid, pid, title, sender, content, time())
            )
            for position, attachment in enumerate(attachments):
                if isinstance(attachment, dict):
                    file_hash = attachment["hash"]
                    display_name = attachment.get("display_name")
                else:
                    file_hash = attachment
                    display_name = None
                self.cursor.execute(
                    """INSERT INTO post_attachments
                       (pid, position, file_hash, display_name) VALUES (?, ?, ?, ?)""",
                    (pid, position, file_hash, display_name),
                )
            self.conn.commit()
            return pid

        with self.lock:
            pid = self._execute_with_retry(insert_post, ambiguous_is_fatal=True)

        if pid is not False:
            self._forum_meta_cache.invalidate(int(fid))
            self._post_detail_cache.invalidate((int(fid), int(pid)))
            self._attachments_cache.invalidate(int(pid))
        return pid

    def get_post_attachments(self, pids) -> dict:
        pid_list = list(dict.fromkeys(int(pid) for pid in pids))
        if not pid_list:
            return {}
        result = {}
        missing = []
        tokens = {}
        for pid in pid_list:
            found, cached, token = self._attachments_cache.get_with_epoch(pid)
            if found:
                if cached:
                    result[pid] = [dict(item) for item in cached]
            else:
                missing.append(pid)
                tokens[pid] = token
        for start in range(0, len(missing), _COMMENT_QUERY_BATCH):
            batch = missing[start:start + _COMMENT_QUERY_BATCH]
            placeholders = ",".join("?" * len(batch))
            rows = self.query(
                """SELECT pid, position, file_hash, display_name FROM post_attachments
                   WHERE pid IN ({}) ORDER BY pid, position""".format(placeholders),
                tuple(batch),
            )
            grouped = {}
            for pid, position, file_hash, display_name in rows:
                grouped.setdefault(int(pid), []).append({
                    "hash": file_hash,
                    "position": position,
                    "display_name": display_name,
                })
            for pid in batch:
                items = grouped.get(pid, [])
                self._attachments_cache.put_if_fresh(pid, tuple(items), tokens[pid])
                if items:
                    result[pid] = [dict(item) for item in items]
        return result

    def count_file_references(self, file_hash : str) -> int:
        rows = self.query(
            "SELECT COUNT(*) FROM post_attachments WHERE file_hash = ?",
            (file_hash,),
        )
        return rows[0][0] if rows else 0

    def get_file_reference_counts(self) -> dict:
        return {
            row[0]: row[1]
            for row in self.query(
                "SELECT file_hash, COUNT(*) FROM post_attachments GROUP BY file_hash"
            )
        }
    
    def pin_post(self, fid : int, pid : int):
        def operation():
            with self.lock:
                self.cursor.execute(
                    "UPDATE forums SET pinned_pid = ? WHERE fid = ? "
                    "AND EXISTS (SELECT 1 FROM contents WHERE fid = ? AND pid = ?)",
                    (pid, fid, fid, pid),
                )
                # MySQL reports zero changed rows when the same post is already pinned.
                self.cursor.execute(
                    "SELECT 1 FROM forums WHERE fid = ? AND pinned_pid = ?",
                    (fid, pid),
                )
                pinned = self.cursor.fetchone() is not None
                self.conn.commit()
                return pinned

        pinned = self._execute_with_retry(operation)
        self._forum_meta_cache.invalidate(int(fid))
        self._pinned_cache.invalidate(int(fid))
        return pinned

    def unpin_post(self, fid : int):
        self.execute("UPDATE forums SET pinned_pid = NULL WHERE fid = ?", (fid,))
        self._forum_meta_cache.invalidate(int(fid))
        self._pinned_cache.invalidate(int(fid))
        return True

    def get_pinned_pid(self, fid : int):
        key = int(fid)
        found, cached, token = self._pinned_cache.get_with_epoch(key)
        if found:
            return cached
        val = None
        try:
            row = self.query("SELECT pinned_pid FROM forums WHERE fid = ?", (key,))
            if row and row[0][0] is not None:
                val = row[0][0]
        except Exception:
            pass
        self._pinned_cache.put_if_fresh(key, val, token)
        return val

    def add_member(self, fid : int, uid : int, role : int = 0):
        self.execute(
            "INSERT OR REPLACE INTO forum_members (fid, uid, role, join_time) VALUES (?, ?, ?, ?)",
            (fid, uid, role, time())
        )
        self._member_role_cache.invalidate((int(fid), int(uid)))
        return True

    def remove_member(self, fid : int, uid : int):
        self.execute(
            "DELETE FROM forum_members WHERE fid = ? AND uid = ?", (fid, uid)
        )
        self._member_role_cache.invalidate((int(fid), int(uid)))
        return True

    def change_member_role(self, fid : int, uid : int, role : int):
        self.execute(
            "UPDATE forum_members SET role = ? WHERE fid = ? AND uid = ?",
            (role, fid, uid)
        )
        self._member_role_cache.invalidate((int(fid), int(uid)))
        return True

    def list_members(self, fid : int):
        return self.query(
            "SELECT fid, uid, role, join_time FROM forum_members WHERE fid = ? ORDER BY role DESC",
            (fid,)
        )

    def get_member_role(self, fid : int, uid : int):
        key = (int(fid), int(uid))
        found, cached, token = self._member_role_cache.get_with_epoch(key)
        if found:
            return cached
        row = self.query(
            "SELECT role FROM forum_members WHERE fid = ? AND uid = ?", key
        )
        val = row[0][0] if row else None
        self._member_role_cache.put_if_fresh(key, val, token)
        return val

    def is_member(self, fid : int, uid : int):
        return self.get_member_role(fid, uid) is not None

    def delete_forum(self, fid : int):
        with self.lock:
            def operation():
                self.cursor.execute("DELETE FROM forums WHERE fid = ?", (fid,))
                self.cursor.execute(
                    "SELECT file_hash FROM post_attachments "
                    "WHERE pid IN (SELECT pid FROM contents WHERE fid = ?)", (fid,))
                attachment_hashes = [row[0] for row in self.cursor.fetchall()]
                self.cursor.execute(
                    "DELETE FROM post_attachments "
                    "WHERE pid IN (SELECT pid FROM contents WHERE fid = ?)", (fid,))
                self.cursor.execute("DELETE FROM contents WHERE fid = ?", (fid,))
                self.cursor.execute("DELETE FROM forum_members WHERE fid = ?", (fid,))
                self.cursor.execute("DELETE FROM post_comments WHERE fid = ?", (fid,))
                self.cursor.execute("DELETE FROM post_comment_stats WHERE fid = ?", (fid,))
                self.conn.commit()
                return attachment_hashes

            attachment_hashes = self._execute_with_retry(operation)
        fid_int = int(fid)
        self._forum_meta_cache.invalidate(fid_int)
        self._pinned_cache.invalidate(fid_int)
        self._member_role_cache.invalidate_predicate(lambda k: k[0] == fid_int)
        self._post_detail_cache.invalidate_predicate(lambda k: k[0] == fid_int)
        self._attachments_cache.clear()
        self._drop_legacy_forum_table(fid)
        return attachment_hashes

    def _drop_legacy_forum_table(self, fid):
        # MySQL commits implicitly around DDL, so run this after the data transaction.
        try:
            self.execute("DROP TABLE IF EXISTS F{}".format(int(fid)))
        except self.dialect.DatabaseError as exc:
            print("[WARN] 无法删除旧版论坛表 F{}: {}".format(fid, exc))

    def delete_post(self, fid : int, pid : int):
        def do_delete():
            self.cursor.execute("DELETE FROM contents WHERE fid = ? AND pid = ?", (fid, pid))
            if self.cursor.rowcount == 0:
                self.conn.commit()
                return []
            self.cursor.execute(
                "SELECT file_hash FROM post_attachments WHERE pid = ? ORDER BY position", (pid,))
            attachment_hashes = [row[0] for row in self.cursor.fetchall()]
            self.cursor.execute("DELETE FROM post_attachments WHERE pid = ?", (pid,))
            self.cursor.execute(
                "DELETE FROM post_comments WHERE fid = ? AND pid = ?", (fid, pid))
            self.cursor.execute("DELETE FROM post_comment_stats WHERE pid = ?", (pid,))
            self.cursor.execute(
                "UPDATE forums SET post_num = CASE WHEN post_num > 0 THEN post_num - 1 ELSE 0 END, "
                "pinned_pid = CASE WHEN pinned_pid = ? THEN NULL ELSE pinned_pid END WHERE fid = ?",
                (pid, fid)
            )
            self.conn.commit()
            return attachment_hashes

        with self.lock:
            attachment_hashes = self._execute_with_retry(do_delete)
        self._forum_meta_cache.invalidate(int(fid))
        self._pinned_cache.invalidate(int(fid))
        self._post_detail_cache.invalidate((int(fid), int(pid)))
        self._attachments_cache.invalidate(int(pid))
        return attachment_hashes

    def clean_user_content(self, uid : int, return_attachment_hashes=False):
        uid = int(uid)
        with self.lock:
            def operation():
                deleted_attachment_hashes = []
                self.cursor.execute("DELETE FROM forum_members WHERE uid = ?", (uid,))
                self.cursor.execute("SELECT fid FROM forums WHERE creater = ?", (uid,))
                deleted_forums = [row[0] for row in self.cursor.fetchall()]

                for fid in deleted_forums:
                    self.cursor.execute("SELECT pid FROM contents WHERE fid = ?", (fid,))
                    for row in self.cursor.fetchall():
                        self.cursor.execute(
                            "SELECT file_hash FROM post_attachments WHERE pid = ? ORDER BY position",
                            (row[0],),
                        )
                        deleted_attachment_hashes.extend(
                            attachment[0] for attachment in self.cursor.fetchall()
                        )
                        self.cursor.execute("DELETE FROM post_attachments WHERE pid = ?", (row[0],))
                    self.cursor.execute("DELETE FROM forums WHERE fid = ?", (fid,))
                    self.cursor.execute("DELETE FROM contents WHERE fid = ?", (fid, ))
                    self.cursor.execute("DELETE FROM forum_members WHERE fid = ?", (fid,))
                    self.cursor.execute("DELETE FROM post_comments WHERE fid = ?", (fid,))
                    self.cursor.execute("DELETE FROM post_comment_stats WHERE fid = ?", (fid,))

                self.cursor.execute("SELECT fid FROM forums")
                remaining_forums = [row[0] for row in self.cursor.fetchall()]
                deleted_posts = {}

                for fid in remaining_forums:
                    self.cursor.execute("SELECT pid FROM contents WHERE creater = ? and fid = ?", (uid, fid))
                    post_ids = [row[0] for row in self.cursor.fetchall()]
                    if not post_ids:
                        continue

                    deleted_posts[fid] = post_ids
                    for pid in post_ids:
                        self.cursor.execute(
                            "SELECT file_hash FROM post_attachments WHERE pid = ? ORDER BY position",
                            (pid,),
                        )
                        deleted_attachment_hashes.extend(
                            attachment[0] for attachment in self.cursor.fetchall()
                        )
                        self.cursor.execute("DELETE FROM post_attachments WHERE pid = ?", (pid,))
                        self.cursor.execute(
                            "DELETE FROM post_comments WHERE fid = ? AND pid = ?",
                            (fid, pid))
                        self.cursor.execute("DELETE FROM post_comment_stats WHERE pid = ?", (pid,))
                    self.cursor.execute("DELETE FROM contents WHERE creater = ? and fid = ?", (uid, fid))
                    self.cursor.execute(
                        "UPDATE forums SET post_num = CASE WHEN post_num >= ? THEN post_num - ? ELSE 0 END, "
                        "pinned_pid = CASE WHEN EXISTS (SELECT 1 FROM contents "
                        "WHERE contents.fid = forums.fid AND contents.pid = forums.pinned_pid) "
                        "THEN pinned_pid ELSE NULL END WHERE fid = ?",
                        (len(post_ids), len(post_ids), fid),
                    )

                # 该用户留下的评论一并删除（帖子/版块已删的评论前面已按 fid/pid 清掉）
                affected_pairs = self.cursor.execute(
                    "SELECT DISTINCT fid, pid FROM post_comments WHERE uid = ?", (uid,)
                ).fetchall()
                self.cursor.execute("DELETE FROM post_comments WHERE uid = ?", (uid,))
                for afid, apid in affected_pairs:
                    self._refresh_post_comment_stat_locked(afid, apid)

                self.conn.commit()
                return deleted_forums, deleted_posts, deleted_attachment_hashes

            deleted_forums, deleted_posts, deleted_attachment_hashes = self._execute_with_retry(operation)

        self._invalidate_all_caches()
        for fid in deleted_forums:
            self._drop_legacy_forum_table(fid)
        if return_attachment_hashes:
            return deleted_attachment_hashes
        return True
