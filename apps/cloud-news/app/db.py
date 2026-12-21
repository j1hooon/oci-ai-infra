"""SQLite persistence layer (WAL mode) for cloud-news."""

from __future__ import annotations

import json
import os
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


class Database:
    def __init__(self, db_path: str) -> None:
        self.db_path = db_path
        self._mem_conn: sqlite3.Connection | None = None
        if db_path == ":memory:":
            self._mem_conn = sqlite3.connect(":memory:", timeout=15.0, check_same_thread=False)
            self._mem_conn.row_factory = sqlite3.Row
            self._mem_conn.execute("PRAGMA foreign_keys=ON;")
        else:
            Path(db_path).parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    @contextmanager
    def connect(self) -> Iterator[sqlite3.Connection]:
        if self._mem_conn is not None:
            try:
                yield self._mem_conn
                self._mem_conn.commit()
            except Exception:
                self._mem_conn.rollback()
                raise
            return

        conn = sqlite3.connect(self.db_path, timeout=15.0)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA synchronous=NORMAL;")
        conn.execute("PRAGMA foreign_keys=ON;")
        conn.execute("PRAGMA busy_timeout=5000;")
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def _init_schema(self) -> None:
        with self.connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS seen_items (
                    source TEXT NOT NULL,
                    item_id TEXT NOT NULL,
                    track TEXT NOT NULL,
                    title TEXT NOT NULL,
                    url TEXT NOT NULL,
                    published_at TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'seen',
                    first_seen_at TEXT NOT NULL,
                    PRIMARY KEY (source, item_id)
                );

                CREATE INDEX IF NOT EXISTS idx_seen_items_track_seen
                    ON seen_items (track, first_seen_at DESC);

                CREATE TABLE IF NOT EXISTS releases (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    source TEXT NOT NULL,
                    item_id TEXT NOT NULL,
                    source_name TEXT NOT NULL,
                    title TEXT NOT NULL,
                    version_tag TEXT NOT NULL DEFAULT '',
                    url TEXT NOT NULL,
                    published_at TEXT NOT NULL,
                    badge TEXT NOT NULL DEFAULT 'Release',
                    is_security INTEGER NOT NULL DEFAULT 0,
                    is_breaking INTEGER NOT NULL DEFAULT 0,
                    summary_ko TEXT NOT NULL,
                    engineer_insight TEXT NOT NULL,
                    raw_excerpt TEXT NOT NULL DEFAULT '',
                    llm_provider TEXT,
                    llm_model TEXT,
                    notified_at TEXT,
                    created_at TEXT NOT NULL,
                    UNIQUE (source, item_id)
                );

                CREATE INDEX IF NOT EXISTS idx_releases_published
                    ON releases (published_at DESC, id DESC);

                CREATE INDEX IF NOT EXISTS idx_releases_flags
                    ON releases (is_security, is_breaking, source);

                CREATE TABLE IF NOT EXISTS briefings (
                    briefing_date TEXT PRIMARY KEY,
                    headline_ko TEXT NOT NULL,
                    overview_ko TEXT NOT NULL,
                    items_json TEXT NOT NULL,
                    candidate_count INTEGER NOT NULL DEFAULT 0,
                    llm_provider TEXT,
                    llm_model TEXT,
                    notified_at TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS run_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    track TEXT NOT NULL,
                    started_at TEXT NOT NULL,
                    finished_at TEXT NOT NULL,
                    status TEXT NOT NULL,
                    fetched_count INTEGER NOT NULL DEFAULT 0,
                    new_count INTEGER NOT NULL DEFAULT 0,
                    published_count INTEGER NOT NULL DEFAULT 0,
                    message TEXT NOT NULL DEFAULT ''
                );

                CREATE INDEX IF NOT EXISTS idx_run_logs_track
                    ON run_logs (track, id DESC);
                """
            )

    def count_seen(self, track: str | None = None) -> int:
        with self.connect() as conn:
            if track:
                row = conn.execute("SELECT COUNT(*) AS cnt FROM seen_items WHERE track = ?", (track,)).fetchone()
            else:
                row = conn.execute("SELECT COUNT(*) AS cnt FROM seen_items").fetchone()
            return int(row["cnt"]) if row else 0

    def count_seen_by_source(self, source: str) -> int:
        with self.connect() as conn:
            row = conn.execute("SELECT COUNT(*) AS cnt FROM seen_items WHERE source = ?", (source,)).fetchone()
            return int(row["cnt"]) if row else 0

    def get_previously_briefed_keys(
        self,
        *,
        exclude_date: str | None = None,
        lookback_days: int = 14,
    ) -> tuple[set[str], set[tuple[str, str]]]:
        """Return (urls, (source, item_id) pairs) already published in prior briefings."""
        urls: set[str] = set()
        keys: set[tuple[str, str]] = set()
        with self.connect() as conn:
            if exclude_date:
                rows = conn.execute(
                    "SELECT items_json FROM briefings WHERE briefing_date != ? ORDER BY briefing_date DESC LIMIT ?",
                    (exclude_date, lookback_days),
                ).fetchall()
            else:
                rows = conn.execute(
                    "SELECT items_json FROM briefings ORDER BY briefing_date DESC LIMIT ?",
                    (lookback_days,),
                ).fetchall()
        for row in rows:
            try:
                items = json.loads(row["items_json"])
            except json.JSONDecodeError:
                continue
            if not isinstance(items, list):
                continue
            for item in items:
                if not isinstance(item, dict):
                    continue
                url = str(item.get("url") or "").strip()
                if url:
                    urls.add(url)
                src = str(item.get("source") or "").strip()
                iid = str(item.get("item_id") or "").strip()
                if src and iid:
                    keys.add((src, iid))
        return urls, keys

    def is_seen(self, source: str, item_id: str) -> bool:
        with self.connect() as conn:
            row = conn.execute(
                "SELECT 1 FROM seen_items WHERE source = ? AND item_id = ?",
                (source, item_id),
            ).fetchone()
            return row is not None

    def mark_seen(
        self,
        *,
        source: str,
        item_id: str,
        track: str,
        title: str,
        url: str,
        published_at: str,
        status: str = "seen",
    ) -> bool:
        """Insert into seen_items if absent. Returns True if newly inserted."""
        now = utc_now_iso()
        with self.connect() as conn:
            cur = conn.execute(
                """
                INSERT OR IGNORE INTO seen_items
                    (source, item_id, track, title, url, published_at, status, first_seen_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (source, item_id, track, title, url, published_at, status, now),
            )
            return cur.rowcount > 0

    def save_release(
        self,
        *,
        source: str,
        item_id: str,
        source_name: str,
        title: str,
        version_tag: str,
        url: str,
        published_at: str,
        badge: str,
        is_security: bool,
        is_breaking: bool,
        summary_ko: str,
        engineer_insight: str,
        raw_excerpt: str,
        llm_provider: str | None,
        llm_model: str | None,
        notified_at: str | None = None,
    ) -> int:
        now = utc_now_iso()
        with self.connect() as conn:
            conn.execute(
                """
                INSERT INTO releases (
                    source, item_id, source_name, title, version_tag, url, published_at,
                    badge, is_security, is_breaking, summary_ko, engineer_insight,
                    raw_excerpt, llm_provider, llm_model, notified_at, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(source, item_id) DO UPDATE SET
                    title = excluded.title,
                    badge = excluded.badge,
                    is_security = excluded.is_security,
                    is_breaking = excluded.is_breaking,
                    summary_ko = excluded.summary_ko,
                    engineer_insight = excluded.engineer_insight,
                    llm_provider = excluded.llm_provider,
                    llm_model = excluded.llm_model,
                    notified_at = COALESCE(releases.notified_at, excluded.notified_at)
                """,
                (
                    source,
                    item_id,
                    source_name,
                    title,
                    version_tag,
                    url,
                    published_at,
                    badge,
                    1 if is_security else 0,
                    1 if is_breaking else 0,
                    summary_ko,
                    engineer_insight,
                    raw_excerpt,
                    llm_provider,
                    llm_model,
                    notified_at,
                    now,
                ),
            )
            row = conn.execute(
                "SELECT id FROM releases WHERE source = ? AND item_id = ?",
                (source, item_id),
            ).fetchone()
            return int(row["id"])

    def mark_release_notified(self, release_id: int) -> None:
        with self.connect() as conn:
            conn.execute(
                "UPDATE releases SET notified_at = ? WHERE id = ?",
                (utc_now_iso(), release_id),
            )

    def save_briefing(
        self,
        *,
        briefing_date: str,
        headline_ko: str,
        overview_ko: str,
        items: list[dict[str, Any]],
        candidate_count: int,
        llm_provider: str | None,
        llm_model: str | None,
        notified_at: str | None = None,
    ) -> None:
        now = utc_now_iso()
        items_json = json.dumps(items, ensure_ascii=False)
        with self.connect() as conn:
            conn.execute(
                """
                INSERT INTO briefings (
                    briefing_date, headline_ko, overview_ko, items_json,
                    candidate_count, llm_provider, llm_model, notified_at,
                    created_at, updated_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(briefing_date) DO UPDATE SET
                    headline_ko = excluded.headline_ko,
                    overview_ko = excluded.overview_ko,
                    items_json = excluded.items_json,
                    candidate_count = excluded.candidate_count,
                    llm_provider = excluded.llm_provider,
                    llm_model = excluded.llm_model,
                    notified_at = COALESCE(briefings.notified_at, excluded.notified_at),
                    updated_at = excluded.updated_at
                """,
                (
                    briefing_date,
                    headline_ko,
                    overview_ko,
                    items_json,
                    candidate_count,
                    llm_provider,
                    llm_model,
                    notified_at,
                    now,
                    now,
                ),
            )

    def mark_briefing_notified(self, briefing_date: str) -> None:
        with self.connect() as conn:
            conn.execute(
                "UPDATE briefings SET notified_at = ?, updated_at = ? WHERE briefing_date = ?",
                (utc_now_iso(), utc_now_iso(), briefing_date),
            )

    def record_run(
        self,
        *,
        track: str,
        started_at: str,
        status: str,
        fetched_count: int,
        new_count: int,
        published_count: int,
        message: str = "",
    ) -> None:
        with self.connect() as conn:
            conn.execute(
                """
                INSERT INTO run_logs
                    (track, started_at, finished_at, status, fetched_count, new_count, published_count, message)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (track, started_at, utc_now_iso(), status, fetched_count, new_count, published_count, message),
            )

    # ------------------------------------------------------------------
    # Read API helpers
    # ------------------------------------------------------------------
    @staticmethod
    def _row_to_release(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": int(row["id"]),
            "source": row["source"],
            "source_name": row["source_name"],
            "item_id": row["item_id"],
            "title": row["title"],
            "version_tag": row["version_tag"],
            "url": row["url"],
            "published_at": row["published_at"],
            "badge": row["badge"],
            "is_security": bool(row["is_security"]),
            "is_breaking": bool(row["is_breaking"]),
            "summary_ko": row["summary_ko"],
            "engineer_insight": row["engineer_insight"],
            "raw_excerpt": row["raw_excerpt"],
            "llm_provider": row["llm_provider"],
            "llm_model": row["llm_model"],
            "notified_at": row["notified_at"],
            "created_at": row["created_at"],
        }

    @staticmethod
    def _row_to_briefing(row: sqlite3.Row) -> dict[str, Any]:
        try:
            items = json.loads(row["items_json"])
        except json.JSONDecodeError:
            items = []
        return {
            "briefing_date": row["briefing_date"],
            "headline_ko": row["headline_ko"],
            "overview_ko": row["overview_ko"],
            "items": items,
            "candidate_count": int(row["candidate_count"]),
            "llm_provider": row["llm_provider"],
            "llm_model": row["llm_model"],
            "notified_at": row["notified_at"],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

    def list_briefings(self, limit: int = 30) -> list[dict[str, Any]]:
        with self.connect() as conn:
            rows = conn.execute(
                """
                SELECT briefing_date, headline_ko, overview_ko, items_json,
                       candidate_count, llm_provider, llm_model, notified_at,
                       created_at, updated_at
                FROM briefings
                ORDER BY briefing_date DESC
                LIMIT ?
                """,
                (limit,),
            ).fetchall()
            result = []
            for r in rows:
                b = self._row_to_briefing(r)
                b["item_count"] = len(b["items"])
                result.append(b)
            return result

    def get_briefing(self, briefing_date: str) -> dict[str, Any] | None:
        with self.connect() as conn:
            row = conn.execute(
                "SELECT * FROM briefings WHERE briefing_date = ?",
                (briefing_date,),
            ).fetchone()
            if not row:
                return None
            data = self._row_to_briefing(row)
            prev_row = conn.execute(
                "SELECT briefing_date FROM briefings WHERE briefing_date < ? ORDER BY briefing_date DESC LIMIT 1",
                (briefing_date,),
            ).fetchone()
            next_row = conn.execute(
                "SELECT briefing_date FROM briefings WHERE briefing_date > ? ORDER BY briefing_date ASC LIMIT 1",
                (briefing_date,),
            ).fetchone()
            data["prev_date"] = prev_row["briefing_date"] if prev_row else None
            data["next_date"] = next_row["briefing_date"] if next_row else None
            return data

    def get_latest_briefing(self) -> dict[str, Any] | None:
        with self.connect() as conn:
            row = conn.execute(
                "SELECT briefing_date FROM briefings ORDER BY briefing_date DESC LIMIT 1"
            ).fetchone()
        if not row:
            return None
        return self.get_briefing(row["briefing_date"])

    def list_releases(
        self,
        *,
        source: str | None = None,
        badge: str | None = None,
        security_only: bool = False,
        breaking_only: bool = False,
        limit: int = 30,
        offset: int = 0,
    ) -> tuple[list[dict[str, Any]], int]:
        where: list[str] = []
        params: list[Any] = []
        if source:
            where.append("source = ?")
            params.append(source)
        if badge:
            where.append("LOWER(badge) = LOWER(?)")
            params.append(badge)
        if security_only:
            where.append("is_security = 1")
        if breaking_only:
            where.append("is_breaking = 1")
        clause = f"WHERE {' AND '.join(where)}" if where else ""
        with self.connect() as conn:
            total_row = conn.execute(f"SELECT COUNT(*) AS cnt FROM releases {clause}", params).fetchone()
            total = int(total_row["cnt"]) if total_row else 0
            rows = conn.execute(
                f"""
                SELECT * FROM releases
                {clause}
                ORDER BY published_at DESC, id DESC
                LIMIT ? OFFSET ?
                """,
                [*params, limit, offset],
            ).fetchall()
            return [self._row_to_release(r) for r in rows], total

    def get_release(self, release_id: int) -> dict[str, Any] | None:
        with self.connect() as conn:
            row = conn.execute("SELECT * FROM releases WHERE id = ?", (release_id,)).fetchone()
            if not row:
                return None
            data = self._row_to_release(row)
            prev_row = conn.execute(
                "SELECT id, title FROM releases WHERE id < ? ORDER BY id DESC LIMIT 1",
                (release_id,),
            ).fetchone()
            next_row = conn.execute(
                "SELECT id, title FROM releases WHERE id > ? ORDER BY id ASC LIMIT 1",
                (release_id,),
            ).fetchone()
            data["prev_release"] = {"id": int(prev_row["id"]), "title": prev_row["title"]} if prev_row else None
            data["next_release"] = {"id": int(next_row["id"]), "title": next_row["title"]} if next_row else None
            return data

    def get_stats(self) -> dict[str, Any]:
        with self.connect() as conn:
            briefings_count = int(conn.execute("SELECT COUNT(*) AS c FROM briefings").fetchone()["c"])
            releases_count = int(conn.execute("SELECT COUNT(*) AS c FROM releases").fetchone()["c"])
            security_count = int(
                conn.execute("SELECT COUNT(*) AS c FROM releases WHERE is_security = 1").fetchone()["c"]
            )
            breaking_count = int(
                conn.execute("SELECT COUNT(*) AS c FROM releases WHERE is_breaking = 1").fetchone()["c"]
            )
            seen_count = int(conn.execute("SELECT COUNT(*) AS c FROM seen_items").fetchone()["c"])
            last_runs = {}
            for tr in ("track_a", "track_b"):
                r = conn.execute(
                    "SELECT started_at, finished_at, status, fetched_count, new_count, published_count, message "
                    "FROM run_logs WHERE track = ? ORDER BY id DESC LIMIT 1",
                    (tr,),
                ).fetchone()
                last_runs[tr] = dict(r) if r else None
            sources = [
                {"source": r["source"], "source_name": r["source_name"], "count": int(r["cnt"])}
                for r in conn.execute(
                    "SELECT source, source_name, COUNT(*) AS cnt FROM releases GROUP BY source, source_name ORDER BY cnt DESC"
                ).fetchall()
            ]
        db_size_bytes = os.path.getsize(self.db_path) if self.db_path != ":memory:" and os.path.exists(self.db_path) else 0
        return {
            "briefings_count": briefings_count,
            "releases_count": releases_count,
            "security_count": security_count,
            "breaking_count": breaking_count,
            "seen_count": seen_count,
            "db_size_bytes": db_size_bytes,
            "last_runs": last_runs,
            "release_sources": sources,
        }
