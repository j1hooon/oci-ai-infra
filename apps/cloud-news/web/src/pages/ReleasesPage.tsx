import * as React from 'react';
import { Link } from 'react-router-dom';
import { AlertTriangle, Filter, ShieldAlert, Tag } from 'lucide-react';
import { api, type ReleasesResponse } from '@/lib/api';
import { formatKstDateTime } from '@/lib/utils';
import { Badge, badgeVariantForLabel } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent } from '@/components/ui/card';
import { Skeleton } from '@/components/ui/skeleton';

type FilterMode = 'all' | 'security' | 'breaking';

export function ReleasesPage() {
  const [mode, setMode] = React.useState<FilterMode>('all');
  const [source, setSource] = React.useState<string>('');
  const [data, setData] = React.useState<ReleasesResponse | null>(null);
  const [loading, setLoading] = React.useState(true);
  const [error, setError] = React.useState<string | null>(null);

  React.useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    api
      .listReleases({
        source: source || undefined,
        securityOnly: mode === 'security',
        breakingOnly: mode === 'breaking',
        limit: 50,
      })
      .then((res) => {
        if (active) setData(res);
      })
      .catch((err: Error) => {
        if (active) setError(err.message);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [mode, source]);

  return (
    <div className="space-y-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h1 className="text-xl font-semibold tracking-tight">릴리스 · 보안 타임라인</h1>
          <p className="mt-1 text-xs text-muted-foreground">
            Track A (6시간 주기, prerelease 제외) · GitHub 정식 릴리스 및 AWS/GCP 보안 권고
          </p>
        </div>
        {data && (
          <span className="text-xs text-muted-foreground tabular-nums">
            총 {data.total}건
          </span>
        )}
      </div>

      {/* Filter Bar */}
      <Card className="p-3.5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="flex flex-wrap items-center gap-1.5">
            <Button
              size="sm"
              variant={mode === 'all' ? 'default' : 'outline'}
              onClick={() => setMode('all')}
            >
              <Tag className="h-3.5 w-3.5" />
              <span>전체</span>
            </Button>
            <Button
              size="sm"
              variant={mode === 'security' ? 'default' : 'outline'}
              onClick={() => setMode('security')}
            >
              <ShieldAlert className="h-3.5 w-3.5" />
              <span>Security</span>
            </Button>
            <Button
              size="sm"
              variant={mode === 'breaking' ? 'default' : 'outline'}
              onClick={() => setMode('breaking')}
            >
              <AlertTriangle className="h-3.5 w-3.5" />
              <span>Breaking</span>
            </Button>
          </div>

          <div className="flex items-center gap-2">
            <Filter className="h-3.5 w-3.5 text-muted-foreground" />
            <select
              aria-label="소스 필터"
              value={source}
              onChange={(e) => setSource(e.target.value)}
              className="h-8 rounded-lg border border-zinc-200 bg-surface px-2.5 text-xs text-foreground focus:outline-none focus:ring-2 focus:ring-indigo-500/40 dark:border-zinc-800"
            >
              <option value="">모든 소스</option>
              {data?.sources.map((s) => (
                <option key={s.source} value={s.source}>
                  {s.source_name} ({s.count})
                </option>
              ))}
            </select>
          </div>
        </div>
      </Card>

      {loading ? (
        <div className="space-y-3">
          {[0, 1, 2, 3].map((i) => (
            <Card key={i} className="p-5">
              <Skeleton className="h-4 w-36" />
              <Skeleton className="mt-2 h-5 w-2/3" />
              <Skeleton className="mt-2 h-10 w-full" />
            </Card>
          ))}
        </div>
      ) : error ? (
        <Card className="p-6 text-xs text-red-500">{error}</Card>
      ) : data && data.releases.length > 0 ? (
        <div className="space-y-3">
          {data.releases.map((rel) => (
            <Link key={rel.id} to={`/releases/${rel.id}`} className="block">
              <Card className="hover:border-indigo-500/40 dark:hover:border-indigo-400/40">
                <CardContent className="p-4 sm:p-5">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="flex flex-wrap items-center gap-1.5">
                      <Badge variant={badgeVariantForLabel(rel.badge)}>{rel.badge}</Badge>
                      {rel.is_breaking && rel.badge !== 'Breaking' && (
                        <Badge variant="breaking">Breaking</Badge>
                      )}
                      <span className="text-xs font-medium text-muted-foreground">
                        {rel.source_name}
                      </span>
                      {rel.version_tag && (
                        <span className="font-mono text-[11px] text-zinc-500 dark:text-zinc-400">
                          {rel.version_tag}
                        </span>
                      )}
                    </div>
                    <span className="text-[11px] text-muted-foreground tabular-nums">
                      {formatKstDateTime(rel.published_at)}
                    </span>
                  </div>
                  <h2 className="mt-2 text-sm font-semibold tracking-tight sm:text-base">
                    {rel.title}
                  </h2>
                  <p className="mt-1.5 line-clamp-2 text-xs leading-relaxed text-zinc-600 dark:text-zinc-300">
                    {rel.summary_ko}
                  </p>
                </CardContent>
              </Card>
            </Link>
          ))}
        </div>
      ) : (
        <Card className="p-8 text-center text-xs text-muted-foreground">
          조건에 해당하는 릴리스·보안 항목이 없습니다.
        </Card>
      )}
    </div>
  );
}
