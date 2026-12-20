"""CLI entrypoint for --dry-run and --run-once track_a|track_b."""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import sys

from app.config import load_settings
from app.db import Database
from app.pipeline import run_track_a, run_track_b


async def _run(args: argparse.Namespace) -> int:
    settings = load_settings()
    logging.basicConfig(
        level=getattr(logging, settings.log_level, logging.INFO),
        format="%(asctime)s %(levelname)s [%(name)s] %(message)s",
    )
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)

    db_path = ":memory:" if args.dry_run and args.ephemeral_db else settings.db_path
    db = Database(db_path)

    results = {}
    if args.run_once == "track_a":
        results["track_a"] = await run_track_a(db, settings, dry_run=args.dry_run, silent=args.silent)
    elif args.run_once == "track_b":
        results["track_b"] = await run_track_b(db, settings, dry_run=args.dry_run, silent=args.silent)
    else:
        results["track_a"] = await run_track_a(db, settings, dry_run=args.dry_run, silent=args.silent)
        results["track_b"] = await run_track_b(db, settings, dry_run=args.dry_run, silent=args.silent)

    print(json.dumps(results, ensure_ascii=False, indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Cloud News crawler CLI")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch feeds, filter, and preview summary/Discord payloads without DB writes or alerts.",
    )
    parser.add_argument(
        "--run-once",
        choices=["track_a", "track_b", "all"],
        default="all",
        help="Run a specific track once and exit.",
    )
    parser.add_argument(
        "--silent",
        action="store_true",
        help="Persist to SQLite without sending Discord notifications.",
    )
    parser.add_argument(
        "--ephemeral-db",
        action="store_true",
        help="Use in-memory SQLite when combined with --dry-run.",
    )
    args = parser.parse_args()
    return asyncio.run(_run(args))


if __name__ == "__main__":
    sys.exit(main())
