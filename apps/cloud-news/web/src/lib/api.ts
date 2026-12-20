export interface BriefingItem {
  source: string;
  source_name: string;
  item_id: string;
  url: string;
  published_at: string;
  title_ko: string;
  one_liner_ko: string;
  engineer_insight: string;
  badge: string;
}

export interface Briefing {
  briefing_date: string;
  headline_ko: string;
  overview_ko: string;
  items: BriefingItem[];
  candidate_count: number;
  llm_provider: string | null;
  llm_model: string | null;
  notified_at: string | null;
  created_at: string;
  updated_at: string;
  prev_date?: string | null;
  next_date?: string | null;
}

export interface ReleaseItem {
  id: number;
  source: string;
  source_name: string;
  item_id: string;
  title: string;
  version_tag: string;
  url: string;
  published_at: string;
  badge: string;
  is_security: boolean;
  is_breaking: boolean;
  summary_ko: string;
  engineer_insight: string;
  raw_excerpt: string;
  llm_provider: string | null;
  llm_model: string | null;
  notified_at: string | null;
  created_at: string;
  prev_release?: { id: number; title: string } | null;
  next_release?: { id: number; title: string } | null;
}

export interface ReleaseSourceCount {
  source: string;
  source_name: string;
  count: number;
}

export interface HomeResponse {
  latest_briefing: Briefing | null;
  recent_releases: ReleaseItem[];
  recent_briefings: Array<{
    briefing_date: string;
    headline_ko: string;
    item_count: number;
  }>;
  stats: {
    briefings_count: number;
    releases_count: number;
    security_count: number;
    breaking_count: number;
    seen_count: number;
    release_sources: ReleaseSourceCount[];
    last_runs: Record<string, { finished_at: string; status: string; published_count: number } | null>;
  };
}

export interface ReleasesResponse {
  releases: ReleaseItem[];
  total: number;
  limit: number;
  offset: number;
  sources: ReleaseSourceCount[];
}

async function fetchJson<T>(url: string): Promise<T> {
  const res = await fetch(url, { headers: { Accept: 'application/json' } });
  if (!res.ok) {
    const body = await res.json().catch(() => ({}));
    throw new Error(body.detail || `요청 실패 (HTTP ${res.status})`);
  }
  return res.json() as Promise<T>;
}

export const api = {
  getHome: () => fetchJson<HomeResponse>('/api/home'),
  getBriefing: (date: string) => fetchJson<Briefing>(`/api/briefings/${encodeURIComponent(date)}`),
  listReleases: (params: {
    source?: string;
    securityOnly?: boolean;
    breakingOnly?: boolean;
    limit?: number;
    offset?: number;
  }) => {
    const qs = new URLSearchParams();
    if (params.source) qs.set('source', params.source);
    if (params.securityOnly) qs.set('security_only', 'true');
    if (params.breakingOnly) qs.set('breaking_only', 'true');
    qs.set('limit', String(params.limit ?? 30));
    qs.set('offset', String(params.offset ?? 0));
    return fetchJson<ReleasesResponse>(`/api/releases?${qs.toString()}`);
  },
  getRelease: (id: string) => fetchJson<ReleaseItem>(`/api/releases/${encodeURIComponent(id)}`),
};
