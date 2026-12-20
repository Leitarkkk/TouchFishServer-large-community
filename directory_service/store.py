"""Dedicated SQLite database, one connection per transaction/request."""

import sqlite3
from contextlib import closing, contextmanager
from pathlib import Path

from invite_codes import generate_code

from .protocol import METADATA, metadata

PAGE_SIZE = 50


class DirectoryStore:
    def __init__(self, path: Path):
        self.path = path
        with self._connect() as db:
            db.execute("BEGIN IMMEDIATE")
            tables = {r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}
            if tables and (
                tables != {"communities"}
                or db.execute("PRAGMA application_id").fetchone()[0] != 0x54464431
            ):
                raise ValueError("use a dedicated directory database")
            db.execute("PRAGMA application_id=0x54464431")  # TFD1
            db.execute("""
                CREATE TABLE IF NOT EXISTS communities (
                    code TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    icon TEXT NOT NULL,
                    base_url TEXT NOT NULL,
                    public_key TEXT NOT NULL,
                    api_min_version INTEGER NOT NULL,
                    state TEXT NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','approved','offline')),
                    listed INTEGER NOT NULL DEFAULT 0 CHECK(listed IN (0,1))
                )
            """)

    @contextmanager
    def _connect(self):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.row_factory = sqlite3.Row
            yield db

    def register(self, **fields):
        data = metadata(**fields)
        with self._connect() as db:
            for _ in range(16):
                code = generate_code()
                inserted = db.execute(
                    """
                    INSERT INTO communities(code, name, icon, base_url, public_key, api_min_version, listed)
                    VALUES (:code, :name, :icon, :base_url, :public_key, :api_min_version, :listed)
                    ON CONFLICT(code) DO NOTHING
                """,
                    {**data, "code": code},
                )
                if inserted.rowcount:
                    return code
            raise RuntimeError("community code collision limit exceeded")

    def update(self, code, **changes):
        if not changes or changes.keys() - {*METADATA, "listed"}:
            raise ValueError("expected public metadata changes")
        with self._connect() as db:
            db.execute("BEGIN IMMEDIATE")  # serialize read/merge/write, including state changes
            row = db.execute("SELECT * FROM communities WHERE code=?", (code,)).fetchone()
            if row is None:
                raise ValueError("unknown community code")
            data = {k: row[k] for k in METADATA}
            data["listed"] = bool(row["listed"])
            data.update(changes)
            db.execute(
                """
                UPDATE communities SET name=:name, icon=:icon, base_url=:base_url,
                    public_key=:public_key, api_min_version=:api_min_version, listed=:listed,
                    state='pending' WHERE code=:code
            """,
                {**metadata(**data), "code": code},
            )

    def _set_state(self, code, state):
        with self._connect() as db:
            if not db.execute(
                "UPDATE communities SET state=? WHERE code=?", (state, code)
            ).rowcount:
                raise ValueError("unknown community code")

    def approve(self, code):
        self._set_state(code, "approved")

    def offline(self, code):
        self._set_state(code, "offline")

    def resolve(self, code):
        with self._connect() as db:
            return db.execute(
                "SELECT * FROM communities WHERE code=? AND state='approved'", (code,)
            ).fetchone()

    def listed(self, after, listing_allowed):
        with self._connect() as db:
            rows = db.execute(
                """
                SELECT code, name, icon, base_url, public_key, api_min_version
                FROM communities WHERE state='approved' AND listed=1 AND code>?
                ORDER BY code
            """,
                (after,),
            )
            page = []
            for row in rows:
                if listing_allowed is not None and listing_allowed(dict(row)) is not True:
                    continue
                if len(page) == PAGE_SIZE:
                    return page, page[-1]["code"]
                page.append(row)
            return page, None
