import * as React from 'react';
import { Link } from 'react-router-dom';
import {
  ArrowRight,
  Calendar,
  ExternalLink,
  Lightbulb,
  ShieldAlert,
  Sparkles,
  Tag,
} from 'lucide-react';
import { api, type HomeResponse } from '@/lib/api';
import { formatKoreanBriefingDate, formatKstShortDate } from '@/lib/utils';
import { Badge, badgeVariantForLabel } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader } from '@/components/ui/card';
import { Skeleton } from '@/components/ui/skeleton';

export function HomePage() {
  const [data, setData] = React.useState<HomeResponse | null>(null);
  const [loading, setLoading] = React.useState(true);
  const [error, setError] = React.useState<string | null>(null);

  React.useEffect(() => {
    let active = true;
    api
      .getHome()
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
  }, []);

  if (loading) {
    return (
      <div className="space-y-6">
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          {[0, 1, 2, 3].map((i) => (
            <Card key={i} className="p-4">
              <Skeleton className="h-3 w-16" />
              <Skeleton className="mt-2 h-7 w-12" />
            </Card>
          ))}
        </div>
        <div className="grid gap-4 lg:grid-cols-12">
          <Card className="p-5 lg:col-span-7">
            <Skeleton className="h-4 w-32" />
            <Skeleton className="mt-3 h-7 w-3/4" />
            <div className="mt-5 space-y-3">
              {[0, 1, 2].map((i) => (
                <Skeleton key={i} className="h-20 w-full" />
              ))}
            </div>
          </Card>
          <Card className="p-5 lg:col-span-5">
            <Skeleton className="h-4 w-28" />
            <div className="mt-4 space-y-3">
              {[0, 1, 2, 3].map((i) => (
                <Skeleton key={i} className="h-14 w-full" />
              ))}
            </div>
          </Card>
        </div>
      </div>
    );
  }

  if (error || !data) {
    return (
      <Card className="p-6">
        <p className="text-sm font-medium text-red-500">데이터를 불러오지 못했습니다.</p>
        <p className="mt-1 text-xs text-muted-foreground">{error || '잠시 후 다시 시도하세요.'}</p>
      </Card>
    );
  }

  const { latest_briefing: briefing, recent_releases: releases, recent_briefings: archive, stats } = data;

  return (
    <div className="space-y-6">
      {/* Compact KPI Bento Bar */}
      <section className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <Card className="p-4">
          <span className="text-[11px] font-medium text-muted-foreground">발행 브리핑</span>
          <div className="mt-1 text-2xl font-semibold tracking-tight tabular-nums">
            {stats.briefings_count}
          </div>
        </Card>
        <Card className="p-4">
          <span className="text-[11px] font-medium text-muted-foreground">릴리스·권고</span>
          <div className="mt-1 text-2xl font-semibold tracking-tight tabular-nums">
            {stats.releases_count}
          </div>
        </Card>
        <Card className="p-4">
          <span className="text-[11px] font-medium text-muted-foreground">보안 알림</span>
          <div className="mt-1 text-2xl font-semibold tracking-tight text-red-500 tabular-nums dark:text-red-400">
            {stats.security_count}
          </div>
        </Card>
        <Card className="p-4">
          <span className="text-[11px] font-medium text-muted-foreground">추적 완료 항목</span>
          <div className="mt-1 text-2xl font-semibold tracking-tight tabular-nums">
            {stats.seen_count}
          </div>
        </Card>
      </section>

      {/* Main Bento Grid */}
      <section className="grid gap-4 lg:grid-cols-12">
        {/* Track B: Latest Morning Briefing */}
        <Card className="lg:col-span-7">
          <CardHeader className="flex-row items-start justify-between gap-3 border-b border-zinc-200/70 pb-4 dark:border-zinc-800/80">
            <div className="space-y-1">
              <div className="flex items-center gap-2">
                <Badge variant="accent">
                  <Sparkles className="h-3 w-3" />
                  <span>모닝 브리핑</span>
                </Badge>
                {briefing && (
                  <span className="text-xs text-muted-foreground tabular-nums">
                    {formatKoreanBriefingDate(briefing.briefing_date)}
                  </span>
                )}
              </div>
              <h1 className="text-lg font-semibold tracking-tight">
                {briefing ? briefing.headline_ko : '아직 발행된 모닝 브리핑이 없습니다'}
              </h1>
              {briefing?.overview_ko && (
                <p className="text-xs leading-relaxed text-muted-foreground">{briefing.overview_ko}</p>
              )}
            </div>
            {briefing && (
              <Button asChild size="sm" variant="outline" className="shrink-0">
                <Link to={`/briefings/${briefing.briefing_date}`}>
                  <span>전체 보기</span>
                  <ArrowRight className="h-3.5 w-3.5" />
                </Link>
              </Button>
            )}
          </CardHeader>
          <CardContent className="divide-y divide-zinc-200/70 pt-0 dark:divide-zinc-800/80">
            {briefing && briefing.items.length > 0 ? (
              briefing.items.map((item, idx) => (
                <article key={`${item.source}-${item.item_id}`} className="py-4 first:pt-4 last:pb-1">
                  <div className="flex items-start justify-between gap-3">
                    <div className="space-y-1.5">
                      <div className="flex flex-wrap items-center gap-1.5">
                        <span className="text-xs font-semibold text-indigo-600 tabular-nums dark:text-indigo-400">
                          0{idx + 1}
                        </span>
                        <Badge variant={badgeVariantForLabel(item.badge)}>{item.badge}</Badge>
                        <span className="text-[11px] text-muted-foreground">{item.source_name}</span>
                      </div>
                      <h2 className="text-sm font-semibold leading-snug tracking-tight">
                        <a
                          href={item.url}
                          target="_blank"
                          rel="noreferrer"
                          className="inline-flex items-center gap-1 hover:text-indigo-600 dark:hover:text-indigo-400"
                        >
                          <span>{item.title_ko}</span>
                          <ExternalLink className="h-3 w-3 shrink-0 opacity-60" />
                        </a>
                      </h2>
                      <p className="text-xs leading-relaxed text-zinc-600 dark:text-zinc-300">
                        {item.one_liner_ko}
                      </p>
                      <div className="flex items-start gap-1.5 rounded-md border border-zinc-200/70 bg-zinc-50/70 px-2.5 py-2 text-[11px] leading-relaxed text-zinc-700 dark:border-zinc-800 dark:bg-zinc-900/60 dark:text-zinc-300">
                        <Lightbulb className="mt-0.5 h-3.5 w-3.5 shrink-0 text-indigo-500 dark:text-indigo-400" />
                        <span>{item.engineer_insight}</span>
                      </div>
                    </div>
                  </div>
                </article>
              ))
            ) : (
              <div className="py-8 text-center text-xs text-muted-foreground">
                매일 08:00 KST에 최근 24시간 고신호 항목 5건이 자동 발행됩니다.
              </div>
            )}
          </CardContent>
        </Card>

        {/* Right Column: Track A Releases & Briefing Archive */}
        <div className="flex flex-col gap-4 lg:col-span-5">
          <Card>
            <CardHeader className="flex-row items-center justify-between border-b border-zinc-200/70 pb-3.5 dark:border-zinc-800/80">
              <div className="flex items-center gap-2">
                <ShieldAlert className="h-4 w-4 text-indigo-500 dark:text-indigo-400" />
                <h2 className="text-sm font-semibold tracking-tight">최근 릴리스·보안</h2>
              </div>
              <Button asChild size="sm" variant="ghost">
                <Link to="/releases">
                  <span>전체</span>
                  <ArrowRight className="h-3.5 w-3.5" />
                </Link>
              </Button>
            </CardHeader>
            <CardContent className="divide-y divide-zinc-200/70 pt-0 dark:divide-zinc-800/80">
              {releases.length > 0 ? (
                releases.map((rel) => (
                  <Link
                    key={rel.id}
                    to={`/releases/${rel.id}`}
                    className="block py-3 transition-colors duration-150 hover:bg-zinc-50/70 dark:hover:bg-zinc-900/50"
                  >
                    <div className="flex items-center justify-between gap-2">
                      <div className="flex items-center gap-1.5">
                        <Badge variant={badgeVariantForLabel(rel.badge)}>{rel.badge}</Badge>
                        <span className="text-xs font-medium text-zinc-700 dark:text-zinc-300">
                          {rel.source_name}
                        </span>
                      </div>
                      <span className="text-[11px] text-muted-foreground tabular-nums">
                        {formatKstShortDate(rel.published_at)}
                      </span>
                    </div>
                    <p className="mt-1 line-clamp-1 text-xs font-medium text-foreground">
                      {rel.title}
                    </p>
                  </Link>
                ))
              ) : (
                <div className="py-6 text-center text-xs text-muted-foreground">
                  수집된 릴리스·보안 항목이 없습니다.
                </div>
              )}
            </CardContent>
          </Card>

          {/* Past Briefings Archive */}
          <Card>
            <CardHeader className="flex-row items-center gap-2 border-b border-zinc-200/70 pb-3.5 dark:border-zinc-800/80">
              <Calendar className="h-4 w-4 text-muted-foreground" />
              <h2 className="text-sm font-semibold tracking-tight">브리핑 아카이브</h2>
            </CardHeader>
            <CardContent className="pt-3">
              {archive.length > 0 ? (
                <div className="space-y-1.5">
                  {archive.slice(0, 7).map((entry) => (
                    <Link
                      key={entry.briefing_date}
                      to={`/briefings/${entry.briefing_date}`}
                      className="flex items-center justify-between rounded-md px-2 py-1.5 text-xs transition-colors duration-150 hover:bg-zinc-100/80 dark:hover:bg-zinc-900"
                    >
                      <span className="font-mono text-[11px] text-muted-foreground tabular-nums">
                        {entry.briefing_date}
                      </span>
                      <span className="mx-2 line-clamp-1 flex-1 text-foreground">
                        {entry.headline_ko}
                      </span>
                      <span className="inline-flex items-center gap-1 text-[11px] text-muted-foreground tabular-nums">
                        <Tag className="h-3 w-3" />
                        {entry.item_count}
                      </span>
                    </Link>
                  ))}
                </div>
              ) : (
                <p className="py-3 text-xs text-muted-foreground">이전 브리핑 기록이 없습니다.</p>
              )}
            </CardContent>
          </Card>
        </div>
      </section>
    </div>
  );
}
