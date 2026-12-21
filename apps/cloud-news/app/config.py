"""Configuration and verified feed registry for cloud-news."""

from __future__ import annotations

import os
from dataclasses import dataclass
from zoneinfo import ZoneInfo

KST = ZoneInfo("Asia/Seoul")


@dataclass(frozen=True)
class FeedSource:
    id: str
    name: str
    track: str  # "track_a" | "track_b"
    kind: str  # "github_release" | "security_bulletin" | "cloud_release_notes" | "cloud_blog" | "security_blog" | "engineering_blog" | "tech_community"
    url: str
    default_badge: str
    lookback_hours: int = 24


# All 19 feed URLs verified live (HTTP 200 valid Atom/RSS XML) from node-worker-amd2 (2026-12-20 / 2026-12-21).
TRACK_A_FEEDS: tuple[FeedSource, ...] = (
    FeedSource(
        id="github:n8n",
        name="n8n",
        track="track_a",
        kind="github_release",
        url="https://github.com/n8n-io/n8n/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="github:coolify",
        name="Coolify",
        track="track_a",
        kind="github_release",
        url="https://github.com/coollabsio/coolify/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="github:beszel",
        name="Beszel",
        track="track_a",
        kind="github_release",
        url="https://github.com/henrygd/beszel/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="github:cloudflared",
        name="cloudflared",
        track="track_a",
        kind="github_release",
        url="https://github.com/cloudflare/cloudflared/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="github:kubernetes",
        name="Kubernetes",
        track="track_a",
        kind="github_release",
        url="https://github.com/kubernetes/kubernetes/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="github:terraform",
        name="Terraform",
        track="track_a",
        kind="github_release",
        url="https://github.com/hashicorp/terraform/releases.atom",
        default_badge="Release",
    ),
    FeedSource(
        id="aws-security",
        name="AWS Security",
        track="track_a",
        kind="security_bulletin",
        url="https://aws.amazon.com/security/security-bulletins/rss/feed/",
        default_badge="Security",
    ),
    FeedSource(
        id="gcp-security",
        name="GCP Security",
        track="track_a",
        kind="security_bulletin",
        url="https://cloud.google.com/feeds/google-cloud-security-bulletins.xml",
        default_badge="Security",
    ),
    FeedSource(
        id="oracle-security",
        name="Oracle Security",
        track="track_a",
        kind="security_bulletin",
        url="https://www.oracle.com/ocom/groups/public/@otn/documents/webcontent/rss-otn-sec.xml",
        default_badge="Security",
    ),
    FeedSource(
        id="oci-releasenotes",
        name="OCI Release Notes",
        track="track_a",
        kind="cloud_release_notes",
        url="https://docs.oracle.com/en-us/iaas/releasenotes/feed/",
        default_badge="Release",
    ),
)

TRACK_B_FEEDS: tuple[FeedSource, ...] = (
    FeedSource(
        id="aws-news",
        name="AWS News Blog",
        track="track_b",
        kind="cloud_blog",
        url="https://aws.amazon.com/blogs/aws/feed/",
        default_badge="Cloud",
        lookback_hours=72,
    ),
    FeedSource(
        id="gcp-blog",
        name="Google Cloud Blog",
        track="track_b",
        kind="cloud_blog",
        url="https://cloudblog.withgoogle.com/rss/",
        default_badge="Cloud",
        lookback_hours=72,
    ),
    FeedSource(
        id="cloudflare-blog",
        name="Cloudflare Blog",
        track="track_b",
        kind="cloud_blog",
        url="https://blog.cloudflare.com/rss/",
        default_badge="Infra",
        lookback_hours=72,
    ),
    FeedSource(
        id="aws-security-blog",
        name="AWS Security Blog",
        track="track_b",
        kind="security_blog",
        url="https://aws.amazon.com/blogs/security/feed/",
        default_badge="Security",
        lookback_hours=72,
    ),
    FeedSource(
        id="the-hacker-news",
        name="The Hacker News",
        track="track_b",
        kind="security_blog",
        url="https://feeds.feedburner.com/TheHackersNews",
        default_badge="Security",
        lookback_hours=36,
    ),
    FeedSource(
        id="github-engineering",
        name="GitHub Engineering",
        track="track_b",
        kind="engineering_blog",
        url="https://github.blog/engineering/feed/",
        default_badge="Dev",
        lookback_hours=72,
    ),
    FeedSource(
        id="infoq",
        name="InfoQ",
        track="track_b",
        kind="engineering_blog",
        url="https://feed.infoq.com/",
        default_badge="Dev",
        lookback_hours=72,
    ),
    FeedSource(
        id="geeknews",
        name="GeekNews",
        track="track_b",
        kind="tech_community",
        url="https://news.hada.io/rss/news",
        default_badge="Dev",
        lookback_hours=30,
    ),
    FeedSource(
        id="hackernews",
        name="Hacker News",
        track="track_b",
        kind="tech_community",
        url="https://hnrss.org/frontpage",
        default_badge="Tech",
        lookback_hours=30,
    ),
)

ALL_FEEDS: tuple[FeedSource, ...] = TRACK_A_FEEDS + TRACK_B_FEEDS


@dataclass(frozen=True)
class Settings:
    public_base_url: str
    db_path: str
    static_dir: str
    n8n_llm_webhook_url: str
    n8n_webhook_secret: str
    discord_webhook_url: str
    admin_token: str
    scheduler_enabled: bool
    track_a_interval_hours: int
    track_a_max_alerts_per_run: int
    track_b_hour_kst: int
    track_b_minute_kst: int
    track_b_top_n: int
    cold_start_mode: str
    http_timeout_seconds: float
    log_level: str


def _env_bool(name: str, default: bool) -> bool:
    val = os.getenv(name)
    if val is None:
        return default
    return val.strip().lower() in ("1", "true", "yes", "on")


def _env_int(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    try:
        parsed = int(raw.strip())
    except ValueError:
        return default
    return max(minimum, min(maximum, parsed))


def _clean_placeholder(val: str) -> str:
    v = val.strip()
    if not v or v.startswith("REPLACE_"):
        return ""
    return v


def load_settings() -> Settings:
    cold_start = os.getenv("COLD_START_MODE", "baseline").strip().lower()
    if cold_start not in ("baseline", "window_24h"):
        cold_start = "baseline"

    return Settings(
        public_base_url=os.getenv("PUBLIC_BASE_URL", "https://news.j1hoon.store").rstrip("/"),
        db_path=os.getenv("DB_PATH", "/data/cloud_news.db"),
        static_dir=os.getenv("STATIC_DIR", "/app/static"),
        n8n_llm_webhook_url=_clean_placeholder(os.getenv("N8N_LLM_WEBHOOK_URL", "")),
        n8n_webhook_secret=_clean_placeholder(os.getenv("N8N_WEBHOOK_SECRET", "")),
        discord_webhook_url=_clean_placeholder(os.getenv("DISCORD_WEBHOOK_URL", "")),
        admin_token=_clean_placeholder(os.getenv("ADMIN_TOKEN", "")),
        scheduler_enabled=_env_bool("SCHEDULER_ENABLED", True),
        track_a_interval_hours=_env_int("TRACK_A_INTERVAL_HOURS", 6, 1, 24),
        track_a_max_alerts_per_run=_env_int("TRACK_A_MAX_ALERTS_PER_RUN", 5, 1, 20),
        track_b_hour_kst=_env_int("TRACK_B_HOUR_KST", 8, 0, 23),
        track_b_minute_kst=_env_int("TRACK_B_MINUTE_KST", 0, 0, 59),
        track_b_top_n=_env_int("TRACK_B_TOP_N", 5, 1, 10),
        cold_start_mode=cold_start,
        http_timeout_seconds=float(_env_int("HTTP_TIMEOUT_SECONDS", 15, 5, 60)),
        log_level=os.getenv("LOG_LEVEL", "INFO").upper(),
    )
