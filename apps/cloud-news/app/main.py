"""FastAPI application: public read API, Bearer-protected admin triggers, /health, SPA static serving."""

from __future__ import annotations

import hmac
import logging
import re
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, Query
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from app.config import ALL_FEEDS, Settings, load_settings
from app.db import Database
from app.pipeline import run_track_a, run_track_b
from app.scheduler import BackgroundScheduler

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or load_settings()
    logging.basicConfig(
        level=getattr(logging, cfg.log_level, logging.INFO),
        format="%(asctime)s %(levelname)s [%(name)s] %(message)s",
    )
    # Prevent httpx from logging sensitive webhook URLs (e.g. Discord webhook token) at INFO level
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)
    db = Database(cfg.db_path)
    scheduler = BackgroundScheduler(db, cfg)

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        scheduler.start()
        try:
            yield
        finally:
            await scheduler.stop()

    app = FastAPI(
        title="Cloud & IT Briefing Hub (news.j1hoon.store)",
        version="1.0.0",
        docs_url=None,
        redoc_url=None,
        lifespan=lifespan,
    )
    app.state.settings = cfg
    app.state.db = db

    def verify_admin(authorization: str | None = Header(default=None)) -> None:
        if not cfg.admin_token:
            raise HTTPException(status_code=503, detail="ADMIN_TOKEN is not configured")
        if not authorization or not authorization.startswith("Bearer "):
            raise HTTPException(status_code=401, detail="Missing Bearer token")
        provided = authorization[7:].strip()
        if not hmac.compare_digest(provided, cfg.admin_token):
            raise HTTPException(status_code=401, detail="Invalid Bearer token")

    # ------------------------------------------------------------------
    # Health & Public Read API
    # ------------------------------------------------------------------
    @app.get("/health")
    def health() -> dict[str, Any]:
        stats = db.get_stats()
        return {
            "status": "ok",
            "service": "cloud-news",
            "feeds_configured": len(ALL_FEEDS),
            "briefings_count": stats["briefings_count"],
            "releases_count": stats["releases_count"],
            "last_runs": stats["last_runs"],
        }

    @app.get("/api/home")
    def api_home() -> dict[str, Any]:
        latest_briefing = db.get_latest_briefing()
        recent_releases, _ = db.list_releases(limit=8, offset=0)
        recent_briefings = db.list_briefings(limit=14)
        stats = db.get_stats()
        return {
            "latest_briefing": latest_briefing,
            "recent_releases": recent_releases,
            "recent_briefings": [
                {
                    "briefing_date": b["briefing_date"],
                    "headline_ko": b["headline_ko"],
                    "item_count": b["item_count"],
                }
                for b in recent_briefings
            ],
            "stats": stats,
        }

    @app.get("/api/briefings")
    def api_list_briefings(limit: int = Query(default=30, ge=1, le=90)) -> dict[str, Any]:
        items = db.list_briefings(limit=limit)
        return {"briefings": items, "count": len(items)}

    @app.get("/api/briefings/{briefing_date}")
    def api_get_briefing(briefing_date: str) -> dict[str, Any]:
        if not DATE_RE.match(briefing_date):
            raise HTTPException(status_code=400, detail="Invalid date format (expected YYYY-MM-DD)")
        data = db.get_briefing(briefing_date)
        if not data:
            raise HTTPException(status_code=404, detail=f"Briefing not found for {briefing_date}")
        return data

    @app.get("/api/releases")
    def api_list_releases(
        source: str | None = Query(default=None),
        badge: str | None = Query(default=None),
        security_only: bool = Query(default=False),
        breaking_only: bool = Query(default=False),
        limit: int = Query(default=30, ge=1, le=100),
        offset: int = Query(default=0, ge=0),
    ) -> dict[str, Any]:
        items, total = db.list_releases(
            source=source,
            badge=badge,
            security_only=security_only,
            breaking_only=breaking_only,
            limit=limit,
            offset=offset,
        )
        stats = db.get_stats()
        return {
            "releases": items,
            "total": total,
            "limit": limit,
            "offset": offset,
            "sources": stats["release_sources"],
        }

    @app.get("/api/releases/{release_id}")
    def api_get_release(release_id: int) -> dict[str, Any]:
        data = db.get_release(release_id)
        if not data:
            raise HTTPException(status_code=404, detail="Release item not found")
        return data

    # ------------------------------------------------------------------
    # Bearer-Protected Admin API
    # ------------------------------------------------------------------
    @app.post("/api/admin/run/{track}", dependencies=[Depends(verify_admin)])
    async def api_admin_run(
        track: str,
        dry_run: bool = Query(default=False),
        silent: bool = Query(default=False),
    ) -> dict[str, Any]:
        if track == "track_a":
            return await run_track_a(db, cfg, dry_run=dry_run, silent=silent)
        if track == "track_b":
            return await run_track_b(db, cfg, dry_run=dry_run, silent=silent)
        raise HTTPException(status_code=400, detail="track must be 'track_a' or 'track_b'")

    @app.post("/api/admin/baseline", dependencies=[Depends(verify_admin)])
    async def api_admin_baseline() -> dict[str, Any]:
        res_a = await run_track_a(db, cfg, dry_run=False, silent=True)
        res_b = await run_track_b(db, cfg, dry_run=False, silent=True)
        return {"ok": True, "track_a": res_a, "track_b": res_b}

    # ------------------------------------------------------------------
    # Static Frontend + SPA Fallback
    # ------------------------------------------------------------------
    static_path = Path(cfg.static_dir)
    assets_path = static_path / "assets"
    if assets_path.is_dir():
        app.mount("/assets", StaticFiles(directory=str(assets_path)), name="assets")

    @app.get("/{full_path:path}", include_in_schema=False)
    def spa_fallback(full_path: str):
        if full_path.startswith("api/"):
            return JSONResponse(status_code=404, content={"detail": "Not Found"})
        candidate = (static_path / full_path).resolve()
        if full_path and candidate.is_file() and static_path.resolve() in candidate.parents:
            return FileResponse(str(candidate))
        index_file = static_path / "index.html"
        if index_file.is_file():
            return FileResponse(str(index_file))
        return JSONResponse(
            status_code=200,
            content={"service": "cloud-news", "status": "api-only", "hint": "Build web/ into STATIC_DIR"},
        )

    return app


app = create_app()
