"""Lightweight asyncio background scheduler (zero external scheduler dependencies)."""

from __future__ import annotations

import asyncio
import logging
from datetime import datetime, timedelta

from app.config import KST, Settings
from app.db import Database
from app.pipeline import run_track_a, run_track_b

logger = logging.getLogger(__name__)


def seconds_until_next_kst(hour: int, minute: int, now_kst: datetime | None = None) -> float:
    now = now_kst or datetime.now(KST)
    target = now.replace(hour=hour, minute=minute, second=0, microsecond=0)
    if target <= now:
        target += timedelta(days=1)
    return max(1.0, (target - now).total_seconds())


class BackgroundScheduler:
    def __init__(self, db: Database, settings: Settings) -> None:
        self.db = db
        self.settings = settings
        self._tasks: list[asyncio.Task[None]] = []
        self._stop_event = asyncio.Event()

    def start(self) -> None:
        if not self.settings.scheduler_enabled:
            logger.info("Background scheduler disabled via SCHEDULER_ENABLED=false")
            return
        self._stop_event.clear()
        self._tasks = [
            asyncio.create_task(self._track_a_loop(), name="track_a_scheduler"),
            asyncio.create_task(self._track_b_loop(), name="track_b_scheduler"),
        ]
        logger.info(
            "Scheduler started: Track A every %dh, Track B daily at %02d:%02d KST",
            self.settings.track_a_interval_hours,
            self.settings.track_b_hour_kst,
            self.settings.track_b_minute_kst,
        )

    async def stop(self) -> None:
        self._stop_event.set()
        for task in self._tasks:
            task.cancel()
        if self._tasks:
            await asyncio.gather(*self._tasks, return_exceptions=True)
        self._tasks.clear()

    async def _sleep_or_stop(self, seconds: float) -> bool:
        try:
            await asyncio.wait_for(self._stop_event.wait(), timeout=seconds)
            return True
        except asyncio.TimeoutError:
            return False

    async def _track_a_loop(self) -> None:
        # Run an initial cold-start baseline or catch-up 20s after boot
        if await self._sleep_or_stop(20.0):
            return
        interval_sec = float(self.settings.track_a_interval_hours * 3600)
        while not self._stop_event.is_set():
            try:
                res = await run_track_a(self.db, self.settings)
                logger.info("Track A completed: %s", res.get("published_count", 0))
            except Exception as exc:
                logger.exception("Track A loop error: %s", exc)
            if await self._sleep_or_stop(interval_sec):
                return

    async def _track_b_loop(self) -> None:
        # On cold start with empty Track B history, silently seed today's briefing 35s after boot
        if self.db.count_seen("track_b") == 0:
            if await self._sleep_or_stop(35.0):
                return
            try:
                res = await run_track_b(self.db, self.settings)
                logger.info("Track B cold-start completed: %s", res.get("briefing_date"))
            except Exception as exc:
                logger.exception("Track B cold-start error: %s", exc)

        while not self._stop_event.is_set():
            wait_sec = seconds_until_next_kst(self.settings.track_b_hour_kst, self.settings.track_b_minute_kst)
            logger.info("Next Track B run in %.0f seconds", wait_sec)
            if await self._sleep_or_stop(wait_sec):
                return
            try:
                res = await run_track_b(self.db, self.settings)
                logger.info("Track B completed for %s", res.get("briefing_date"))
            except Exception as exc:
                logger.exception("Track B loop error: %s", exc)
            # Avoid double-triggering within the same minute
            if await self._sleep_or_stop(65.0):
                return
