"""Unit tests for cloud-news feed parsing, filtering, dedup, cold-start, and API auth."""

from __future__ import annotations

import asyncio
import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import AsyncMock, patch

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
    build_track_b_prompt,
    enforce_source_diversity,
    format_briefing_discord_message,
    format_release_discord_message,
    summarize_briefing,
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

    def test_backfill_items_translated_via_fast_lane(self) -> None:
        now = datetime(2026, 12, 29, 8, 0, tzinfo=timezone.utc)
        candidates = [
            FeedItem("hackernews", "Hacker News", "track_b", "tech_community", "h1", "Ansible Galaxy Breach", "https://hn/1", now, "", "Supply chain incident", "Security", lookback_hours=30),
            FeedItem("github-engineering", "GitHub Engineering", "track_b", "engineering_blog", "gh1", "GitHub DNS Re-architecture", "https://gh/1", now, "", "DNS resilience", "Cloud", lookback_hours=72),
            FeedItem("the-hacker-news", "The Hacker News", "track_b", "security_blog", "t1", "Cacti Auth Bypass CVE", "https://thn/1", now, "", "Critical bypass", "Security", lookback_hours=36),
            FeedItem("the-hacker-news", "The Hacker News", "track_b", "security_blog", "t2", "Gemini Crypto Cracking Guardrails", "https://thn/2", now, "", "AI guardrails", "AI", lookback_hours=36),
            FeedItem("the-hacker-news", "The Hacker News", "track_b", "security_blog", "t3", "HaloPSA RCE Incident", "https://thn/3", now, "", "RCE vulnerability", "Security", lookback_hours=36),
            FeedItem("infoq", "InfoQ", "track_b", "engineering_blog", "i1", "Google Enhances AI-Assisted Android CLI", "https://infoq/1", now, "", "Google expanded Android CLI and agent skills", "Dev", lookback_hours=72),
            FeedItem("gcp-blog", "Google Cloud Blog", "track_b", "cloud_blog", "gcp1", "High-side DevX with Google Distributed Cloud", "https://gcp/1", now, "", "Air-gapped cloud DevX", "Cloud", lookback_hours=72),
        ]

        # Prompt explicitly exposes [source=...] IDs and diversity guard
        sys_p, user_p = build_track_b_prompt("2026-12-29", candidates, top_n=5)
        self.assertIn("[source=infoq | InfoQ | engineering_blog]", user_p)
        self.assertIn("AT MOST 2 items sharing the same [source=...]", sys_p)

        cfg = Settings(
            public_base_url="https://news.j1hoon.store",
            db_path=":memory:",
            static_dir="/tmp/missing",
            n8n_llm_webhook_url="https://n8n.j1hoon.store/webhook/llm-json",
            n8n_webhook_secret="dummy",
            discord_webhook_url="",
            admin_token="dummy",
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

        # Case A (Dec 29 regression): LONG returns 5 items with 3 from the-hacker-news -> slot 5 backfilled via FAST
        long_response_case_a = {
            "headline_ko": "테스트 헤드라인 A",
            "overview_ko": "테스트 개요 A",
            "items": [
                {"index": 0, "title_ko": "Ansible 침해 사고", "one_liner_ko": "요약 0", "engineer_insight": "인사이트 0", "badge": "Security"},
                {"index": 1, "title_ko": "GitHub DNS 개편", "one_liner_ko": "요약 1", "engineer_insight": "인사이트 1", "badge": "Cloud"},
                {"index": 2, "title_ko": "Cacti 인증 우회", "one_liner_ko": "요약 2", "engineer_insight": "인사이트 2", "badge": "Security"},
                {"index": 3, "title_ko": "Gemini 보안 제한", "one_liner_ko": "요약 3", "engineer_insight": "인사이트 3", "badge": "AI"},
                {"index": 4, "title_ko": "HaloPSA RCE (3번째 THN -> 탈락 대상)", "one_liner_ko": "요약 4", "engineer_insight": "인사이트 4", "badge": "Security"},
            ],
        }
        fast_response_infoq = {
            "title_ko": "구글, AI 기반 Android CLI 및 스킬 업데이트 공개",
            "one_liner_ko": "구글이 에이전트 기반 안드로이드 개발을 지원하는 Android CLI와 스킬 저장소를 확장했습니다.",
            "engineer_insight": "CLI와 스킬 인터페이스를 표준화해 AI DevX 자동화 파이프라인 적용 범위를 넓혔습니다.",
            "badge": "AI",
        }

        mock_llm = AsyncMock(
            side_effect=[
                (long_response_case_a, "gemini", "gemini-3.5-flash-lite"),
                (fast_response_infoq, "groq", "openai/gpt-oss-20b"),
            ]
        )
        with patch("app.summarizer.call_n8n_llm_json", mock_llm):
            briefing, prov, model = asyncio.run(summarize_briefing(cfg, "2026-12-29", candidates))

        self.assertEqual(prov, "gemini")
        self.assertEqual(len(briefing["items"]), 5)
        self.assertEqual(mock_llm.await_count, 2)
        self.assertEqual(mock_llm.await_args_list[1].kwargs["lane"], "FAST")
        item5 = briefing["items"][4]
        self.assertEqual(item5["source"], "infoq")
        self.assertEqual(item5["title_ko"], "구글, AI 기반 Android CLI 및 스킬 업데이트 공개")
        self.assertNotIn("선별된 고신호 기술 아티클입니다.", item5["engineer_insight"])
        self.assertNotIn("_needs_backfill_summary", item5)

        # Case B (Dec 28 regression): LONG returns 4 items from only 2 sources -> Pass 2 backfills 3rd source via FAST
        long_response_case_b = {
            "headline_ko": "테스트 헤드라인 B",
            "overview_ko": "테스트 개요 B",
            "items": [
                {"index": 2, "title_ko": "THN 1", "one_liner_ko": "요약", "engineer_insight": "인사이트", "badge": "Security"},
                {"index": 3, "title_ko": "THN 2", "one_liner_ko": "요약", "engineer_insight": "인사이트", "badge": "AI"},
                {"index": 4, "title_ko": "THN 3 (탈락)", "one_liner_ko": "요약", "engineer_insight": "인사이트", "badge": "Security"},
                {"index": 5, "title_ko": "InfoQ 1", "one_liner_ko": "요약", "engineer_insight": "인사이트", "badge": "Dev"},
            ],
        }
        fast_backfill_1 = {"title_ko": "HN 백필 한국어 요약", "one_liner_ko": "한국어 요약", "engineer_insight": "클라우드 인사이트", "badge": "Security"}
        fast_backfill_2 = {"title_ko": "GitHub 백필 한국어 요약", "one_liner_ko": "한국어 요약", "engineer_insight": "클라우드 인사이트", "badge": "Cloud"}
        mock_llm_b = AsyncMock(
            side_effect=[
                (long_response_case_b, "gemini", "gemini-3.5-flash-lite"),
                (fast_backfill_1, "groq", "openai/gpt-oss-20b"),
                (fast_backfill_2, "groq", "openai/gpt-oss-20b"),
            ]
        )
        with patch("app.summarizer.call_n8n_llm_json", mock_llm_b):
            briefing_b, _, _ = asyncio.run(summarize_briefing(cfg, "2026-12-28", candidates))

        self.assertEqual(len(briefing_b["items"]), 5)
        self.assertGreaterEqual(len({it["source"] for it in briefing_b["items"]}), 3)
        for it in briefing_b["items"]:
            self.assertNotIn("선별된 고신호 기술 아티클입니다.", it["engineer_insight"])
            self.assertNotIn("_needs_backfill_summary", it)

        # Case C: If FAST backfill fails, falls back gracefully without leaking internal keys
        mock_llm_c = AsyncMock(
            side_effect=[
                (long_response_case_a, "gemini", "gemini-3.5-flash-lite"),
                (None, None, None),
            ]
        )
        with patch("app.summarizer.call_n8n_llm_json", mock_llm_c):
            briefing_c, _, _ = asyncio.run(summarize_briefing(cfg, "2026-12-29", candidates))

        self.assertEqual(len(briefing_c["items"]), 5)
        self.assertNotIn("_needs_backfill_summary", briefing_c["items"][4])


if __name__ == "__main__":
    unittest.main()
