"""Lightweight Atom/RSS 2.0 feed fetcher, parser, and signal filter."""

from __future__ import annotations

import hashlib
import html
import logging
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from typing import Iterable

import httpx

from app.config import FeedSource

logger = logging.getLogger(__name__)

MAX_FEED_BYTES = 2_000_000  # Cap individual feed download at 2MB to protect 256m container RAM

PRERELEASE_RE = re.compile(
    r"(?i)(?:(?:^|[\s._/-])(alpha|beta|rc\d*|pre(?:release)?|canary|nightly|dev\d*|snapshot|preview|experimental)(?:$|[\s._/-]|\d)|[-.]next(?:$|[\s._/-]|\d))"
)

# Core infrastructure keyword filter for high-volume cloud release notes (e.g., OCI Release Notes)
OCI_CORE_INFRA_RE = re.compile(
    r"(?i)\b("
    r"compute|networking|vcn|subnet|route\s+table|internet\s+gateway|nat\s+gateway|service\s+gateway|"
    r"load\s+balancer|oke|kubernetes|container\s+engine|object\s+storage|block\s+volume|boot\s+volume|"
    r"security|iam|identity|vault|bastion|dns|waf|cloud\s+guard|certificates|kms|"
    r"a1\.flex|ampere|arm64|free\s+tier|oracle\s+linux|ubuntu|deprecation|deprecated|breaking|end\s+of\s+support|cve-\d{4}-\d+|vulnerabilit(?:y|ies)"
    r")\b"
)

OCI_TUTORIAL_NOISE_RE = re.compile(r"(?i)^(?:new\s+tutorial:|resource\s+analytics\b|oracle\s+fusion\b|netsuite\b)")

SECURITY_RE = re.compile(
    r"(?i)\b(cve-\d{4}-\d+|ghsa-[a-z0-9-]+|security|vulnerabilit(?:y|ies)|xss|csrf|ssrf|rce|auth(?:entication)?\s+bypass|privilege\s+escalation|critical\s+patch|advisory|bulletin|post[- ]quantum|pqc|ml-kem|zero[- ]day|breach|ransomware)\b"
)

BREAKING_RE = re.compile(
    r"(?i)\b(breaking\s+change|breaking:|deprecated|deprecation|removal|removed\s+support|migration\s+required|incompatible|drop(?:ped|s)?\s+support|end\s+of\s+support)\b"
)

# Low-signal Track B noise patterns (regional rollouts, PR/podcasts, pure embedded/RF hardware hobbies, link portals)
LOW_SIGNAL_RE = re.compile(
    r"(?i)("
    r"\bnow\s+available\s+in\b|"
    r"\bavailable\s+in\s+(?:the\s+)?(?:aws|google\s+cloud|asia\s+pacific|europe|us\s+east|us\s+west|middle\s+east|africa|south\s+america|canada|tokyo|seoul|osaka|sydney|london|frankfurt|ireland|singapore|mumbai|zurich|milan|spain|stockholm|paris|jakarta|hyderabad|melbourne|calgary|mexico|thailand|taiwan)\b|"
    r"\bexpands?\s+(?:availability|to\s+additional\s+regions?)\b|"
    r"\b(?:customer\s+story|case\s+study|how\s+[A-Z][\w&.-]+\s+uses|webinar|register\s+now|join\s+us\s+at|podcast|summit\s+recap|partner\s+award|gartner\s+magic\s+quadrant|forrester\s+wave)\b|"
    r"\b(?:minor\s+bug\s+fixes|patch\s+release\s+v?\d+\.\d+\.\d+)\b|"
    r"\b(?:esp32|esp8266|arduino|stm32|rp2040|raspberry\s+pi\s+pico|microcontroller|lora(?:wan)?|sdr|software[- ]defined\s+radio|ham\s+radio|amateur\s+radio|diy\s+(?:cell\s+tower|base\s+station|antenna|radio))\b|"
    r"(?:아두이노|마이크로컨트롤러|무선통신\s*취미|자작\s*기지국|기지국\s*만들기|라디오\s*수신기|링크\s*모음\s*포털)"
    r")"
)

HIGH_SIGNAL_KEYWORDS_RE = re.compile(
    r"(?i)\b("
    r"kubernetes|k8s|docker|terraform|cloudflare|aws|gcp|oci|oracle|linux|linux\s+kernel|postgres(?:ql)?|sqlite|redis|iceberg|"
    r"ai|llm|mcp|agent|agentic|copilot|cursor|devx|codebase|context\s+engineering|evals|kiro|"
    r"security|cve|pqc|post[- ]quantum|ml-kem|ml-dsa|zero\s+trust|supply\s+chain|codeql|zero[- ]day|breach|outage|postmortem|"
    r"architecture|benchmark|pricing|free\s+tier|gpu|serverless|wasm|ebpf|cilium|opentelemetry|otel|"
    r"rust|python|typescript|n8n|self-host|devops|sre|network|dns|bgp|tls"
    r")\b"
)


@dataclass
class FeedItem:
    source: str
    source_name: str
    track: str
    kind: str
    item_id: str
    title: str
    url: str
    published_at: datetime
    version_tag: str
    summary_text: str
    default_badge: str
    lookback_hours: int = 24
    is_security: bool = False
    is_breaking: bool = False
    signal_score: float = 0.0

    @property
    def published_iso(self) -> str:
        return self.published_at.astimezone(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def strip_html(raw: str, max_chars: int = 2400) -> str:
    if not raw:
        return ""
    text = raw[:50_000]
    text = re.sub(r"(?is)<script\b[^>]*>.*?</script>", " ", text)
    text = re.sub(r"(?is)<style\b[^>]*>.*?</style>", " ", text)
    text = re.sub(r"(?s)<!--.*?-->", " ", text)
    text = re.sub(r"(?i)</?(?:p|div|br|li|h[1-6]|tr|section|article|pre|blockquote)\b[^>]*>", "\n", text)
    text = re.sub(r"</?[a-zA-Z][a-zA-Z0-9:-]*(?:\s[^<>]*)?/?>", " ", text)
    text = html.unescape(text)
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n[ \t]+", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()[:max_chars]


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.rsplit("}", 1)[1].lower()
    return tag.lower()


def _child_text(elem: ET.Element, *names: str) -> str:
    wanted = {n.lower() for n in names}
    for child in elem:
        if _local_tag(child.tag) in wanted:
            txt = "".join(child.itertext()).strip()
            if txt:
                return txt
    return ""


def _atom_link(elem: ET.Element) -> str:
    fallback = ""
    for child in elem:
        if _local_tag(child.tag) == "link":
            href = (child.attrib.get("href") or "").strip()
            rel = (child.attrib.get("rel") or "alternate").strip().lower()
            if href and rel == "alternate":
                return href
            if href and not fallback:
                fallback = href
            txt = (child.text or "").strip()
            if txt and not fallback:
                fallback = txt
    return fallback


def parse_timestamp(raw: str) -> datetime:
    if not raw or not raw.strip():
        return datetime.now(timezone.utc)
    val = raw.strip()
    try:
        iso = val.replace("Z", "+00:00")
        dt = datetime.fromisoformat(iso)
        return dt.astimezone(timezone.utc) if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        pass
    try:
        dt = parsedate_to_datetime(val)
        return dt.astimezone(timezone.utc) if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except (TypeError, ValueError):
        return datetime.now(timezone.utc)


def extract_version_tag(title: str, url: str) -> str:
    m = re.search(r"/releases/tag/([^/?#]+)", url)
    if m:
        return m.group(1).strip()
    m2 = re.search(r"\b(v?\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.-]+)?)\b", title)
    return m2.group(1) if m2 else ""


def is_prerelease(title: str, version_tag: str) -> bool:
    return bool(PRERELEASE_RE.search(version_tag or "") or PRERELEASE_RE.search(title or ""))


def is_low_signal_track_b(title: str, summary: str) -> bool:
    haystack = f"{title}\n{summary[:350]}"
    return bool(LOW_SIGNAL_RE.search(haystack))


def is_oci_core_infra_release(title: str, summary: str) -> bool:
    """Keep high-signal OCI core infrastructure / security / deprecation release notes only."""
    if OCI_TUTORIAL_NOISE_RE.search(title or ""):
        return False
    haystack = f"{title}\n{summary[:600]}"
    return bool(OCI_CORE_INFRA_RE.search(haystack))


def score_track_b_item(item: FeedItem, now_utc: datetime) -> float:
    score = 1.0
    # Give primary engineering, security, and cloud blogs fair footing against high-volume community feeds
    if item.kind in ("cloud_blog", "security_blog", "engineering_blog"):
        score += 1.5
    else:
        score += 1.0

    combined = f"{item.title} {item.summary_text[:500]}"
    kw_hits = len(set(m.group(0).lower() for m in HIGH_SIGNAL_KEYWORDS_RE.finditer(combined)))
    score += min(kw_hits * 0.45, 3.2)

    if SECURITY_RE.search(combined):
        score += 1.5
    if BREAKING_RE.search(combined):
        score += 1.0

    window = float(max(24, item.lookback_hours or 24))
    age_hours = max(0.0, (now_utc - item.published_at).total_seconds() / 3600.0)
    score += max(0.0, (window - age_hours) / window) * 1.0
    return round(score, 3)


def parse_feed_xml(xml_text: str, source: FeedSource) -> list[FeedItem]:
    if not xml_text or not xml_text.strip():
        return []
    # Strip any UTF-8 BOM and control characters invalid in XML 1.0
    cleaned = xml_text.lstrip("\ufeff").strip()
    cleaned = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", cleaned)
    try:
        root = ET.fromstring(cleaned)
    except ET.ParseError as exc:
        logger.warning("XML parse failed for %s (%s): %s", source.id, source.url, exc)
        return []

    root_name = _local_tag(root.tag)
    entries: list[ET.Element] = []
    is_atom = root_name == "feed"

    if is_atom:
        entries = [el for el in root if _local_tag(el.tag) == "entry"]
    else:
        for ch in root:
            if _local_tag(ch.tag) == "channel":
                entries.extend(el for el in ch if _local_tag(el.tag) == "item")
        if not entries:
            entries = [el for el in root.iter() if _local_tag(el.tag) == "item"]

    items: list[FeedItem] = []
    for entry in entries[:50]:
        title = strip_html(_child_text(entry, "title"), max_chars=240)
        url = _atom_link(entry) if is_atom else _child_text(entry, "link")
        if not url:
            url = _atom_link(entry)
        raw_id = _child_text(entry, "id", "guid")
        if not raw_id:
            raw_id = hashlib.sha256(f"{source.id}|{url}|{title}".encode("utf-8")).hexdigest()[:32]
        raw_date = _child_text(entry, "updated", "published", "pubDate", "date")
        published_at = parse_timestamp(raw_date)
        raw_body = _child_text(entry, "content", "encoded", "summary", "description")
        summary_text = strip_html(raw_body, max_chars=2000)

        if not title or not url:
            continue

        version_tag = extract_version_tag(title, url) if source.kind == "github_release" else ""
        combined = f"{title}\n{summary_text[:600]}"
        is_sec = source.kind == "security_bulletin" or bool(SECURITY_RE.search(combined))
        is_brk = bool(BREAKING_RE.search(combined))

        items.append(
            FeedItem(
                source=source.id,
                source_name=source.name,
                track=source.track,
                kind=source.kind,
                item_id=raw_id[:250],
                title=title,
                url=url,
                published_at=published_at,
                version_tag=version_tag,
                summary_text=summary_text,
                default_badge="Security" if is_sec else ("Breaking" if is_brk else source.default_badge),
                lookback_hours=source.lookback_hours,
                is_security=is_sec,
                is_breaking=is_brk,
            )
        )
    return items


async def fetch_feeds(
    sources: Iterable[FeedSource],
    timeout_seconds: float = 15.0,
) -> tuple[list[FeedItem], list[dict[str, str]]]:
    """Fetch all sources sequentially/bounded to stay gentle on 1/8 OCPU worker RAM."""
    all_items: list[FeedItem] = []
    errors: list[dict[str, str]] = []
    headers = {
        "User-Agent": "oci-cloud-news/1.0 (+https://news.j1hoon.store)",
        "Accept": "application/atom+xml, application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.1",
    }
    async with httpx.AsyncClient(timeout=timeout_seconds, follow_redirects=True, headers=headers) as client:
        for src in sources:
            try:
                resp = await client.get(src.url)
                if resp.status_code != 200:
                    errors.append({"source": src.id, "error": f"HTTP {resp.status_code}"})
                    logger.warning("Feed %s returned HTTP %s", src.id, resp.status_code)
                    continue
                raw_bytes = resp.content[:MAX_FEED_BYTES]
                text = raw_bytes.decode(resp.encoding or "utf-8", errors="replace")
                parsed = parse_feed_xml(text, src)
                all_items.extend(parsed)
            except Exception as exc:
                errors.append({"source": src.id, "error": str(exc)})
                logger.warning("Feed %s fetch error: %s", src.id, exc)
    return all_items, errors


def filter_track_a_items(items: list[FeedItem]) -> list[FeedItem]:
    """Exclude prereleases and filter noisy cloud release notes to core infra items, newest first."""
    kept: list[FeedItem] = []
    for item in items:
        if item.kind == "github_release" and is_prerelease(item.title, item.version_tag):
            continue
        if item.kind == "cloud_release_notes" and not is_oci_core_infra_release(item.title, item.summary_text):
            continue
        kept.append(item)
    kept.sort(key=lambda x: x.published_at, reverse=True)
    return kept


def filter_track_b_candidates(
    items: list[FeedItem],
    *,
    now_utc: datetime | None = None,
    window_hours: int | None = None,
    exclude_urls: set[str] | None = None,
    exclude_item_keys: set[tuple[str, str]] | None = None,
    max_per_source: int = 4,
    max_candidates: int = 28,
) -> list[FeedItem]:
    """Apply differential lookback, prior-date dedup, low-signal/embedded filter, and per-source cap."""
    now = now_utc or datetime.now(timezone.utc)
    blocked_urls = exclude_urls or set()
    blocked_keys = exclude_item_keys or set()
    seen_urls: set[str] = set()
    by_source: dict[str, list[FeedItem]] = {}

    for item in items:
        effective_hours = window_hours if window_hours is not None else (item.lookback_hours or 24)
        cutoff = now - timedelta(hours=effective_hours)
        if item.published_at < cutoff:
            continue
        if item.url in seen_urls or item.url in blocked_urls:
            continue
        if (item.source, item.item_id) in blocked_keys:
            continue
        if is_low_signal_track_b(item.title, item.summary_text):
            continue
        seen_urls.add(item.url)
        item.signal_score = score_track_b_item(item, now)
        by_source.setdefault(item.source, []).append(item)

    # Sort each source's candidates and enforce per-source cap before LLM curation
    capped_buckets: dict[str, list[FeedItem]] = {}
    for src, bucket in by_source.items():
        bucket.sort(key=lambda x: (x.signal_score, x.published_at), reverse=True)
        capped_buckets[src] = bucket[:max_per_source]

    # Round-robin interleave across sources (ordered by each source's top score) so no single source dominates
    source_order = sorted(
        capped_buckets.keys(),
        key=lambda s: (capped_buckets[s][0].signal_score, capped_buckets[s][0].published_at),
        reverse=True,
    )
    interleaved: list[FeedItem] = []
    for slot in range(max_per_source):
        for src in source_order:
            bucket = capped_buckets[src]
            if slot < len(bucket):
                interleaved.append(bucket[slot])
                if len(interleaved) >= max_candidates:
                    return interleaved
    return interleaved
