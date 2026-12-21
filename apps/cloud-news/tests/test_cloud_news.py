"""Unit tests for cloud-news feed parsing, filtering, dedup, cold-start, and API auth."""

from __future__ import annotations

import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

from fastapi.testclient import TestClient

from app.config import FeedSource, Settings
from app.db import Database
from app.feeds import (
    FeedItem,
    filter_track_a_items,
    filter_track_b_candidates,
    is_low_signal_track_b,
    is_oci_core_infra_release,
    is_prerelease,
    parse_feed_xml,
)
from app.main import create_app
from app.summarizer import (
    enforce_source_diversity,
    format_briefing_discord_message,
    format_release_discord_message,
)


SAMPLE_ATOM = """<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Release notes from n8n</title>
  <entry>
    <id>tag:github.com,2008:Repository/123/n8n@3.6.3</id>
    <updated>2026-12-20T05:00:00Z</updated>
    <link rel="alternate" type="text/html" href="https://github.com/n8n-io/n8n/releases/tag/n8n%403.6.3"/>
    <title>n8n@3.6.3</title>
    <content type="html">&lt;p&gt;Fixes CVE-2026-99999 auth bypass vulnerability.&lt;/p&gt;</content>
  </entry>
  <entry>
    <id>tag:github.com,2008:Repository/123/n8n@3.7.0-rc.1</id>
    <updated>2026-12-20T06:00:00Z</updated>
    <link rel="alternate" type="text/html" href="https://github.com/n8n-io/n8n/releases/tag/n8n%403.7.0-rc.1"/>
    <title>n8n@3.7.0-rc.1</title>
    <content type="html">&lt;p&gt;Release candidate preview&lt;/p&gt;</content>
  </entry>
</feed>
"""

SAMPLE_RSS = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>AWS News Blog</title>
    <item>
      <guid>aws-1</guid>
      <title>Amazon Aurora now available in Europe (Zurich) region</title>
      <link>https://aws.amazon.com/blogs/aws/aurora-zurich/</link>
      <pubDate>Sun, 20 Dec 2026 02:00:00 +0000</pubDate>
      <description>Regional expansion announcement.</description>
    </item>
    <item>
      <guid>aws-2</guid>
      <title>Introducing Kubernetes 1.35 Zero-Downtime Control Plane Upgrades</title>
      <link>https://aws.amazon.com/blogs/aws/k8s-zero-downtime/</link>
      <pubDate>Sun, 20 Dec 2026 04:00:00 +0000</pubDate>
      <description>&lt;p&gt;Deep architectural dive into zero-downtime Kubernetes control plane upgrades and etcd snapshots.&lt;/p&gt;</description>
    </item>
  </channel>
</rss>
"""


class CloudNewsTests(unittest.TestCase):
    def test_prerelease_filter(self) -> None:
        self.assertTrue(is_prerelease("v1.32.0-rc.1", "v1.32.0-rc.1"))
        self.assertTrue(is_prerelease("n8n@3.7.0-beta.2", "n8n@3.7.0-beta.2"))
        self.assertTrue(is_prerelease("v2.0.0-alpha.1", "v2.0.0-alpha.1"))
        self.assertFalse(is_prerelease("n8n@3.6.3", "n8n@3.6.3"))
        self.assertFalse(is_prerelease("v1.10.2", "v1.10.2"))

    def test_atom_parsing_and_security_classification(self) -> None:
        src = FeedSource("github:n8n", "n8n", "track_a", "github_release", "https://example.com", "Release")
        parsed = parse_feed_xml(SAMPLE_ATOM, src)
        self.assertEqual(len(parsed), 2)
        filtered = filter_track_a_items(parsed)
        self.assertEqual(len(filtered), 1)
        self.assertEqual(filtered[0].title, "n8n@3.6.3")
        self.assertTrue(filtered[0].is_security)
        self.assertEqual(filtered[0].default_badge, "Security")

    def test_rss_parsing_and_track_b_low_signal_filter(self) -> None:
        src = FeedSource("aws-news", "AWS News Blog", "track_b", "cloud_blog", "https://example.com", "Cloud")
        parsed = parse_feed_xml(SAMPLE_RSS, src)
        self.assertEqual(len(parsed), 2)
        self.assertTrue(is_low_signal_track_b(parsed[0].title, parsed[0].summary_text))
        self.assertFalse(is_low_signal_track_b(parsed[1].title, parsed[1].summary_text))
        now = datetime(2026, 12, 20, 8, 0, tzinfo=timezone.utc)
        kept = filter_track_b_candidates(parsed, now_utc=now, window_hours=24)
        self.assertEqual(len(kept), 1)
        self.assertEqual(kept[0].item_id, "aws-2")

    def test_db_dedup_and_briefing_navigation(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            db = Database(os.path.join(tmpdir, "test.db"))
            self.assertTrue(
                db.mark_seen(
                    source="github:n8n",
                    item_id="rel-1",
                    track="track_a",
                    title="n8n@3.6.3",
                    url="https://example.com/1",
                    published_at="2026-12-20T01:00:00Z",
                )
            )
            # Duplicate insert must be ignored
            self.assertFalse(
                db.mark_seen(
                    source="github:n8n",
                    item_id="rel-1",
                    track="track_a",
                    title="n8n@3.6.3",
                    url="https://example.com/1",
                    published_at="2026-12-20T01:00:00Z",
                )
            )

            db.save_briefing(
                briefing_date="2026-12-19",
                headline_ko="12-19 헤드라인",
                overview_ko="개요",
                items=[{"title_ko": "항목 1", "badge": "Cloud"}],
                candidate_count=5,
                llm_provider="gemini",
                llm_model="gemini-3.8-flash",
            )
            db.save_briefing(
                briefing_date="2026-12-20",
                headline_ko="12-20 헤드라인",
                overview_ko="개요",
                items=[{"title_ko": "항목 2", "badge": "Security"}],
                candidate_count=6,
                llm_provider="gemini",
                llm_model="gemini-3.8-flash",
            )
            b20 = db.get_briefing("2026-12-20")
            self.assertIsNotNone(b20)
            assert b20 is not None
            self.assertEqual(b20["prev_date"], "2026-12-19")
            self.assertIsNone(b20["next_date"])

    def test_discord_message_formatting_length(self) -> None:
        rel_msg = format_release_discord_message(
            "https://news.j1hoon.store",
            {
                "id": 42,
                "source_name": "AWS Security",
                "title": "AWS-2026-001",
                "is_security": True,
                "is_breaking": False,
                "summary_ko": "중요 보안 권고입니다.",
            },
        )
        self.assertIn("[Security]", rel_msg)
        self.assertIn("https://news.j1hoon.store/releases/42", rel_msg)
        self.assertLessEqual(len(rel_msg), 1900)

        br_msg = format_briefing_discord_message(
            "https://news.j1hoon.store",
            "2026-12-20",
            {
                "headline_ko": "클라우드 핵심 5선",
                "items": [{"badge": "Cloud", "title_ko": f"항목 {i}"} for i in range(1, 6)],
            },
        )
        self.assertIn("https://news.j1hoon.store/briefings/2026-12-20", br_msg)
        self.assertLessEqual(len(br_msg), 1900)

    def test_fastapi_public_and_admin_auth(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            cfg = Settings(
                public_base_url="https://news.j1hoon.store",
                db_path=os.path.join(tmpdir, "api.db"),
                static_dir=os.path.join(tmpdir, "missing_static"),
                n8n_llm_webhook_url="",
                n8n_webhook_secret="",
                discord_webhook_url="",
                admin_token="unit-test-secret-token",
                scheduler_enabled=False,
                track_a_interval_hours=6,
                track_a_max_alerts_per_run=5,
                track_b_hour_kst=8,
                track_b_minute_kst=0,
                track_b_top_n=5,
                cold_start_mode="baseline",
                http_timeout_seconds=10.0,
                log_level="WARNING",
            )
            app = create_app(cfg)
            with TestClient(app) as client:
                r_health = client.get("/health")
                self.assertEqual(r_health.status_code, 200)
                self.assertEqual(r_health.json()["status"], "ok")

                r_home = client.get("/api/home")
                self.assertEqual(r_home.status_code, 200)

                # Admin endpoint without token must be 401
                r_unauth = client.post("/api/admin/run/track_a?dry_run=true")
                self.assertEqual(r_unauth.status_code, 401)

                # Admin endpoint with wrong token must be 401
                r_wrong = client.post(
                    "/api/admin/run/track_a?dry_run=true",
                    headers={"Authorization": "Bearer wrong-token"},
                )
                self.assertEqual(r_wrong.status_code, 401)

    def test_oci_core_infra_and_embedded_filters(self) -> None:
        self.assertTrue(
            is_oci_core_infra_release(
                "OCI Kubernetes Engine (OKE) support for separate default public and private load balancer",
                "",
            )
        )
        self.assertFalse(is_oci_core_infra_release("Resource Analytics - December 2026", "New dashboard chart"))
        self.assertFalse(is_oci_core_infra_release("New tutorial: Use Cursor with LiteLLM on OCI Generative AI", ""))

        self.assertTrue(is_low_signal_track_b("Building a DIY cell tower base station with ESP32 and SDR", ""))
        self.assertTrue(is_low_signal_track_b("아두이노로 만든 자작 기지국 프로젝트", ""))
        self.assertFalse(is_low_signal_track_b("Your Post-Quantum Migration Needs Five Deadlines (ML-KEM)", ""))

    def test_differential_lookback_prior_dedup_and_diversity(self) -> None:
        now = datetime(2026, 12, 21, 12, 0, tzinfo=timezone.utc)
        items = [
            # 60h old official blog (lookback 72h -> MUST KEEP)
            FeedItem("aws-security-blog", "AWS Security Blog", "track_b", "security_blog", "a1", "Defending AI agents on AWS", "https://aws/1", now - timedelta(hours=60), "", "Zero Trust security", "Security", lookback_hours=72),
            # 40h old community item (lookback 30h -> MUST DROP)
            FeedItem("geeknews", "GeekNews", "track_b", "tech_community", "g_old", "Old GeekNews item", "https://gn/old", now - timedelta(hours=40), "", "dev", "Dev", lookback_hours=30),
            # 10h old GeekNews items (6 items -> MUST CAP at 4 before LLM)
            *[
                FeedItem("geeknews", "GeekNews", "track_b", "tech_community", f"g{i}", f"GeekNews AI DevX {i}", f"https://gn/{i}", now - timedelta(hours=5 + i), "", "AI agent", "Dev", lookback_hours=30)
                for i in range(6)
            ],
            # Prior-day already briefed URL (MUST DROP)
            FeedItem("infoq", "InfoQ", "track_b", "engineering_blog", "i_dup", "Already published yesterday", "https://infoq/dup", now - timedelta(hours=10), "", "Kubernetes", "Dev", lookback_hours=72),
            # Fresh InfoQ + THN items
            FeedItem("infoq", "InfoQ", "track_b", "engineering_blog", "i1", "Copilot Fusion Agentic Coding", "https://infoq/1", now - timedelta(hours=8), "", "AI DevX", "Dev", lookback_hours=72),
            FeedItem("the-hacker-news", "The Hacker News", "track_b", "security_blog", "t1", "Post-Quantum Migration Deadlines", "https://thn/1", now - timedelta(hours=4), "", "PQC ML-KEM", "Security", lookback_hours=36),
        ]

        candidates = filter_track_b_candidates(
            items,
            now_utc=now,
            exclude_urls={"https://infoq/dup"},
            max_per_source=4,
            max_candidates=20,
        )
        urls = [c.url for c in candidates]
        self.assertIn("https://aws/1", urls)
        self.assertNotIn("https://gn/old", urls)
        self.assertNotIn("https://infoq/dup", urls)
        self.assertLessEqual(sum(1 for c in candidates if c.source == "geeknews"), 4)

        # Even if LLM greedily picks 5 GeekNews items, enforce_source_diversity caps <=2 per source and >=3 distinct sources
        greedy_llm_picks = [
            {"source": "geeknews", "source_name": "GeekNews", "item_id": f"g{i}", "url": f"https://gn/{i}", "published_at": now.isoformat(), "title_ko": f"G{i}", "one_liner_ko": "o", "engineer_insight": "e", "badge": "Dev"}
            for i in range(5)
        ]
        enforced = enforce_source_diversity(greedy_llm_picks, candidates, top_n=5, max_per_source=2, min_distinct_sources=3)
        self.assertEqual(len(enforced), 5)
        self.assertLessEqual(sum(1 for x in enforced if x["source"] == "geeknews"), 2)
        self.assertGreaterEqual(len({x["source"] for x in enforced}), 3)

    def test_prior_briefing_keys_exclude_today(self) -> None:
        db = Database(":memory:")
        db.save_briefing(
            briefing_date="2026-12-20",
            headline_ko="h20",
            overview_ko="o20",
            items=[{"source": "geeknews", "item_id": "g1", "url": "https://gn/yesterday"}],
            candidate_count=1,
            llm_provider="gemini",
            llm_model="m",
        )
        db.save_briefing(
            briefing_date="2026-12-21",
            headline_ko="h21",
            overview_ko="o21",
            items=[{"source": "infoq", "item_id": "i1", "url": "https://infoq/today"}],
            candidate_count=1,
            llm_provider="gemini",
            llm_model="m",
        )
        urls, keys = db.get_previously_briefed_keys(exclude_date="2026-12-21")
        self.assertIn("https://gn/yesterday", urls)
        self.assertNotIn("https://infoq/today", urls)
        self.assertIn(("geeknews", "g1"), keys)
        self.assertNotIn(("infoq", "i1"), keys)


if __name__ == "__main__":
    unittest.main()
