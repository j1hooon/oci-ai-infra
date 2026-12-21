"""Track A (Release/Security) and Track B (Daily 08:00 KST Morning Briefing) pipelines."""

from __future__ import annotations

import logging
from datetime import datetime, timedelta, timezone
from typing import Any

from app.config import KST, TRACK_A_FEEDS, TRACK_B_FEEDS, Settings
from app.db import Database, utc_now_iso
from app.feeds import (
    fetch_feeds,
    filter_track_a_items,
    filter_track_b_candidates,
)
from app.summarizer import (
    format_briefing_discord_message,
    format_release_discord_message,
    send_discord_message,
    summarize_briefing,
    summarize_release,
)

logger = logging.getLogger(__name__)


async def run_track_a(
    db: Database,
    settings: Settings,
    *,
    dry_run: bool = False,
    silent: bool = False,
) -> dict[str, Any]:
    """Fetch Track A release/security feeds, filter prereleases, store new items, alert Discord."""
    started_at = utc_now_iso()
    raw_items, feed_errors = await fetch_feeds(TRACK_A_FEEDS, timeout_seconds=settings.http_timeout_seconds)
    filtered = filter_track_a_items(raw_items)
    existing_seen = db.count_seen("track_a")
    is_cold_start = existing_seen == 0

    # Cold start protection: prevent flooding Discord with historical releases on first boot
    if is_cold_start and settings.cold_start_mode == "baseline":
        seeded_ids: list[int] = []
        if not dry_run:
            for item in filtered:
                db.mark_seen(
                    source=item.source,
                    item_id=item.item_id,
                    track="track_a",
                    title=item.title,
                    url=item.url,
                    published_at=item.published_iso,
                    status="baseline",
                )
            # Silently seed latest 3 items for initial dashboard view (no Discord alerts)
            for item in filtered[:3]:
                summary, provider, model = await summarize_release(settings, item, dry_run=False)
                rel_id = db.save_release(
                    source=item.source,
                    item_id=item.item_id,
                    source_name=item.source_name,
                    title=item.title,
                    version_tag=item.version_tag,
                    url=item.url,
                    published_at=item.published_iso,
                    badge=summary["badge"],
                    is_security=summary["is_security"],
                    is_breaking=summary["is_breaking"],
                    summary_ko=summary["summary_ko"],
                    engineer_insight=summary["engineer_insight"],
                    raw_excerpt=item.summary_text[:1800],
                    llm_provider=provider,
                    llm_model=model,
                    notified_at=None,
                )
                seeded_ids.append(rel_id)
            db.record_run(
                track="track_a",
                started_at=started_at,
                status="baseline",
                fetched_count=len(filtered),
                new_count=len(filtered),
                published_count=len(seeded_ids),
                message=f"Cold-start baseline initialized ({len(filtered)} marked seen, {len(seeded_ids)} silent seeds, 0 alerts)",
            )
        return {
            "track": "track_a",
            "mode": "cold_start_baseline",
            "dry_run": dry_run,
            "fetched_count": len(filtered),
            "new_count": len(filtered),
            "published_count": len(seeded_ids) if not dry_run else min(3, len(filtered)),
            "notified_count": 0,
            "feed_errors": feed_errors,
            "sample_titles": [f"[{i.source_name}] {i.title}" for i in filtered[:5]],
        }

    # Normal run (or newly added Track A source baseline protection)
    cutoff = datetime.now(timezone.utc) - timedelta(hours=24)
    source_seen_counts: dict[str, int] = {}
    new_source_buckets: dict[str, list[Any]] = {}
    new_items = []
    for item in filtered:
        if item.source not in source_seen_counts:
            source_seen_counts[item.source] = db.count_seen_by_source(item.source)
        # Protect against historical Discord floods whenever a brand-new Track A source is introduced
        if source_seen_counts[item.source] == 0 and settings.cold_start_mode == "baseline":
            new_source_buckets.setdefault(item.source, []).append(item)
            continue
        if db.is_seen(item.source, item.item_id):
            continue
        if is_cold_start and item.published_at < cutoff:
            if not dry_run:
                db.mark_seen(
                    source=item.source,
                    item_id=item.item_id,
                    track="track_a",
                    title=item.title,
                    url=item.url,
                    published_at=item.published_iso,
                    status="skipped_old",
                )
            continue
        new_items.append(item)

    baseline_seeded: list[dict[str, Any]] = []
    if new_source_buckets and not dry_run:
        for src_id, bucket in new_source_buckets.items():
            for item in bucket:
                db.mark_seen(
                    source=item.source,
                    item_id=item.item_id,
                    track="track_a",
                    title=item.title,
                    url=item.url,
                    published_at=item.published_iso,
                    status="baseline",
                )
            # Silently seed up to 1 latest item per newly added source (zero Discord alerts)
            for item in bucket[:1]:
                summary, provider, model = await summarize_release(settings, item, dry_run=False)
                rel_id = db.save_release(
                    source=item.source,
                    item_id=item.item_id,
                    source_name=item.source_name,
                    title=item.title,
                    version_tag=item.version_tag,
                    url=item.url,
                    published_at=item.published_iso,
                    badge=summary["badge"],
                    is_security=summary["is_security"],
                    is_breaking=summary["is_breaking"],
                    summary_ko=summary["summary_ko"],
                    engineer_insight=summary["engineer_insight"],
                    raw_excerpt=item.summary_text[:1800],
                    llm_provider=provider,
                    llm_model=model,
                    notified_at=None,
                )
                baseline_seeded.append({"id": rel_id, "source": src_id, "title": item.title, "badge": summary["badge"]})

    # Cap alerts per run to prevent bursts
    capped = new_items[: settings.track_a_max_alerts_per_run]
    overflow = new_items[settings.track_a_max_alerts_per_run :]

    published: list[dict[str, Any]] = []
    notified_count = 0
    preview_messages: list[str] = []

    for item in capped:
        summary, provider, model = await summarize_release(settings, item, dry_run=dry_run)
        if dry_run:
            mock_rel = {
                "id": 0,
                "source_name": item.source_name,
                "title": item.title,
                "is_security": summary["is_security"],
                "is_breaking": summary["is_breaking"],
                "summary_ko": summary["summary_ko"],
            }
            preview_messages.append(format_release_discord_message(settings.public_base_url, mock_rel))
            published.append({"source": item.source, "title": item.title, "badge": summary["badge"]})
            continue

        db.mark_seen(
            source=item.source,
            item_id=item.item_id,
            track="track_a",
            title=item.title,
            url=item.url,
            published_at=item.published_iso,
            status="published",
        )
        rel_id = db.save_release(
            source=item.source,
            item_id=item.item_id,
            source_name=item.source_name,
            title=item.title,
            version_tag=item.version_tag,
            url=item.url,
            published_at=item.published_iso,
            badge=summary["badge"],
            is_security=summary["is_security"],
            is_breaking=summary["is_breaking"],
            summary_ko=summary["summary_ko"],
            engineer_insight=summary["engineer_insight"],
            raw_excerpt=item.summary_text[:1800],
            llm_provider=provider,
            llm_model=model,
        )
        release_record = db.get_release(rel_id)
        if release_record and not silent:
            msg = format_release_discord_message(settings.public_base_url, release_record)
            if await send_discord_message(settings, msg, dry_run=False):
                db.mark_release_notified(rel_id)
                notified_count += 1
        published.append({"id": rel_id, "source": item.source, "title": item.title, "badge": summary["badge"]})

    # Mark overflow items seen so they don't flood future runs
    if not dry_run:
        for item in overflow:
            db.mark_seen(
                source=item.source,
                item_id=item.item_id,
                track="track_a",
                title=item.title,
                url=item.url,
                published_at=item.published_iso,
                status="capped",
            )
        db.record_run(
            track="track_a",
            started_at=started_at,
            status="ok",
            fetched_count=len(filtered),
            new_count=len(new_items),
            published_count=len(published) + len(baseline_seeded),
            message=f"Published {len(published)} releases, baseline_seeded {len(baseline_seeded)}, notified {notified_count}, overflow {len(overflow)}",
        )

    per_source_counts: dict[str, int] = {}
    for item in filtered:
        per_source_counts[item.source] = per_source_counts.get(item.source, 0) + 1

    return {
        "track": "track_a",
        "mode": "normal",
        "dry_run": dry_run,
        "fetched_count": len(filtered),
        "per_source_counts": per_source_counts,
        "new_count": len(new_items),
        "published_count": len(published),
        "baseline_seeded": baseline_seeded,
        "notified_count": notified_count,
        "overflow_capped": len(overflow),
        "published": published,
        "discord_previews": preview_messages,
        "feed_errors": feed_errors,
    }


async def run_track_b(
    db: Database,
    settings: Settings,
    *,
    dry_run: bool = False,
    silent: bool = False,
    briefing_date: str | None = None,
) -> dict[str, Any]:
    """Curate top 5 diverse high-signal items with differential lookback, prior-date dedup, and 1 Discord link."""
    started_at = utc_now_iso()
    now_kst = datetime.now(KST)
    target_date = briefing_date or now_kst.strftime("%Y-%m-%d")

    raw_items, feed_errors = await fetch_feeds(TRACK_B_FEEDS, timeout_seconds=settings.http_timeout_seconds)
    existing_seen = db.count_seen("track_b")
    is_cold_start = existing_seen == 0

    raw_counts_by_source: dict[str, int] = {}
    for item in raw_items:
        raw_counts_by_source[item.source] = raw_counts_by_source.get(item.source, 0) + 1

    # Exclude items already published in previous dates' briefings (allow overwriting target_date cleanly)
    prev_urls, prev_keys = db.get_previously_briefed_keys(exclude_date=target_date, lookback_days=14)
    working_pool = filter_track_b_candidates(
        raw_items,
        exclude_urls=prev_urls,
        exclude_item_keys=prev_keys,
        max_per_source=4,
        max_candidates=28,
    )

    candidate_counts_by_source: dict[str, int] = {}
    for cand in working_pool:
        candidate_counts_by_source[cand.source] = candidate_counts_by_source.get(cand.source, 0) + 1

    # Cold start baseline mode: publish today's initial briefing silently (no Discord spam)
    suppress_discord = silent or (is_cold_start and settings.cold_start_mode == "baseline")

    if not working_pool:
        if not dry_run:
            db.record_run(
                track="track_b",
                started_at=started_at,
                status="skipped_empty",
                fetched_count=len(raw_items),
                new_count=0,
                published_count=0,
                message="No unseen high-signal Track B candidates within lookback windows",
            )
        return {
            "track": "track_b",
            "briefing_date": target_date,
            "dry_run": dry_run,
            "fetched_count": len(raw_items),
            "raw_counts_by_source": raw_counts_by_source,
            "candidate_counts_by_source": candidate_counts_by_source,
            "candidate_count": 0,
            "published_count": 0,
            "notified": False,
            "feed_errors": feed_errors,
        }

    briefing, provider, model = await summarize_briefing(
        settings, target_date, working_pool, dry_run=dry_run
    )
    discord_msg = format_briefing_discord_message(settings.public_base_url, target_date, briefing)
    notified = False

    if not dry_run:
        db.save_briefing(
            briefing_date=target_date,
            headline_ko=briefing["headline_ko"],
            overview_ko=briefing["overview_ko"],
            items=briefing["items"],
            candidate_count=len(working_pool),
            llm_provider=provider,
            llm_model=model,
        )
        # Mark only published items as briefed so unpicked 72h candidates remain eligible next day if still top-signal
        for pub in briefing["items"]:
            db.mark_seen(
                source=str(pub.get("source") or ""),
                item_id=str(pub.get("item_id") or ""),
                track="track_b",
                title=str(pub.get("title_ko") or ""),
                url=str(pub.get("url") or ""),
                published_at=str(pub.get("published_at") or utc_now_iso()),
                status="baseline" if suppress_discord else "briefed",
            )
        if not suppress_discord and briefing["items"]:
            notified = await send_discord_message(settings, discord_msg, dry_run=False)
            if notified:
                db.mark_briefing_notified(target_date)
        db.record_run(
            track="track_b",
            started_at=started_at,
            status="baseline" if suppress_discord else "ok",
            fetched_count=len(raw_items),
            new_count=len(working_pool),
            published_count=len(briefing["items"]),
            message=f"Published briefing {target_date} ({len(briefing['items'])} items, notified={notified})",
        )

    return {
        "track": "track_b",
        "briefing_date": target_date,
        "mode": "cold_start_baseline" if suppress_discord else "normal",
        "dry_run": dry_run,
        "fetched_count": len(raw_items),
        "raw_counts_by_source": raw_counts_by_source,
        "candidate_counts_by_source": candidate_counts_by_source,
        "candidate_count": len(working_pool),
        "published_count": len(briefing["items"]),
        "notified": notified,
        "llm_provider": provider,
        "llm_model": model,
        "headline_ko": briefing["headline_ko"],
        "discord_preview": discord_msg if dry_run else None,
        "feed_errors": feed_errors,
    }
