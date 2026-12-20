import * as React from 'react';
import { Link, useParams } from 'react-router-dom';
import {
  ArrowLeft,
  ChevronLeft,
  ChevronRight,
  Copy,
  ExternalLink,
  Lightbulb,
  Sparkles,
} from 'lucide-react';
import { api, type Briefing } from '@/lib/api';
import { formatKoreanBriefingDate, formatKstDateTime } from '@/lib/utils';
import { Badge, badgeVariantForLabel } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader } from '@/components/ui/card';
import { Skeleton } from '@/components/ui/skeleton';
import { useToast } from '@/components/Toast';

export function BriefingPage() {
  const { date } = useParams<{ date: string }>();
  const { pushToast } = useToast();
  const [data, setData] = React.useState<Briefing | null>(null);
  const [loading, setLoading] = React.useState(true);
  const [error, setError] = React.useState<string | null>(null);

  React.useEffect(() => {
    if (!date) return;
    let active = true;
    setLoading(true);
    setError(null);
    api
      .getBriefing(date)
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
  }, [date]);

  const copyUrl = async () => {
    try {
      await navigator.clipboard.writeText(window.location.href);
      pushToast('브리핑 링크를 복사했습니다.');
    } catch {
      pushToast('클립보드 복사에 실패했습니다.', 'error');
    }
  };

  if (loading) {
    return (
      <div className="space-y-4">
        <Skeleton className="h-8 w-40" />
        <Card className="p-6">
          <Skeleton className="h-7 w-2/3" />
          <Skeleton className="mt-2 h-4 w-full" />
        </Card>
        {[0, 1, 2].map((i) => (
          <Card key={i} className="p-5">
            <Skeleton className="h-5 w-1/2" />
            <Skeleton className="mt-2 h-14 w-full" />
          </Card>
        ))}
      </div>
    );
  }

  if (error || !data) {
    return (
      <Card className="p-6">
        <p className="text-sm font-medium text-red-500">
          {date} 브리핑을 찾을 수 없습니다.
        </p>
        <p className="mt-1 text-xs text-muted-foreground">{error}</p>
        <Button asChild size="sm" variant="outline" className="mt-4">
          <Link to="/">
            <ArrowLeft className="h-3.5 w-3.5" />
            <span>홈으로 돌아가기</span>
          </Link>
        </Button>
      </Card>
    );
  }

  return (
    <div className="space-y-5">
      {/* Top Navigation */}
      <div className="flex flex-wrap items-center justify-between gap-2">
        <Button asChild size="sm" variant="ghost">
          <Link to="/">
            <ArrowLeft className="h-3.5 w-3.5" />
            <span>대시보드</span>
          </Link>
        </Button>
        <div className="flex items-center gap-1.5">
          <Button size="sm" variant="outline" onClick={copyUrl}>
            <Copy className="h-3.5 w-3.5" />
            <span>링크 복사</span>
          </Button>
          {data.prev_date && (
            <Button asChild size="sm" variant="outline">
              <Link to={`/briefings/${data.prev_date}`}>
                <ChevronLeft className="h-3.5 w-3.5" />
                <span className="tabular-nums">{data.prev_date}</span>
              </Link>
            </Button>
          )}
          {data.next_date && (
            <Button asChild size="sm" variant="outline">
              <Link to={`/briefings/${data.next_date}`}>
                <span className="tabular-nums">{data.next_date}</span>
                <ChevronRight className="h-3.5 w-3.5" />
              </Link>
            </Button>
          )}
        </div>
      </div>

      {/* Header Summary Card */}
      <Card>
        <CardHeader className="space-y-2">
          <div className="flex flex-wrap items-center gap-2">
            <Badge variant="accent">
              <Sparkles className="h-3 w-3" />
              <span>모닝 브리핑</span>
            </Badge>
            <span className="text-xs font-medium text-muted-foreground tabular-nums">
              {formatKoreanBriefingDate(data.briefing_date)}
            </span>
            <span className="text-[11px] text-muted-foreground tabular-nums">
              후보 {data.candidate_count}건 중 핵심 {data.items.length}건 선별
            </span>
          </div>
          <h1 className="text-xl font-semibold tracking-tight sm:text-2xl">{data.headline_ko}</h1>
          <p className="text-sm leading-relaxed text-zinc-600 dark:text-zinc-300">
            {data.overview_ko}
          </p>
          <div className="pt-1 text-[11px] text-muted-foreground tabular-nums">
            갱신: {formatKstDateTime(data.updated_at)}
            {data.llm_model ? ` · 요약 모델: ${data.llm_provider}/${data.llm_model}` : ''}
          </div>
        </CardHeader>
      </Card>

      {/* Curated Top 5 Cards */}
      <div className="space-y-3">
        {data.items.map((item, idx) => (
          <Card key={`${item.source}-${item.item_id}`}>
            <CardContent className="p-5">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="font-mono text-xs font-semibold text-indigo-600 tabular-nums dark:text-indigo-400">
                    #{idx + 1}
                  </span>
                  <Badge variant={badgeVariantForLabel(item.badge)}>{item.badge}</Badge>
                  <span className="text-xs font-medium text-muted-foreground">
                    {item.source_name}
                  </span>
                </div>
                <span className="text-[11px] text-muted-foreground tabular-nums">
                  {formatKstDateTime(item.published_at)}
                </span>
              </div>

              <h2 className="mt-2.5 text-base font-semibold leading-snug tracking-tight">
                {item.title_ko}
              </h2>

              <p className="mt-2 text-sm leading-relaxed text-zinc-700 dark:text-zinc-300">
                {item.one_liner_ko}
              </p>

              <div className="mt-3 rounded-lg border border-indigo-500/20 bg-indigo-500/[0.04] p-3 dark:border-indigo-400/20 dark:bg-indigo-500/[0.07]">
                <div className="flex items-center gap-1.5 text-[11px] font-semibold text-indigo-600 dark:text-indigo-300">
                  <Lightbulb className="h-3.5 w-3.5" />
                  <span>클라우드 엔지니어 관점 인사이트</span>
                </div>
                <p className="mt-1 text-xs leading-relaxed text-zinc-700 dark:text-zinc-200">
                  {item.engineer_insight}
                </p>
              </div>

              <div className="mt-3.5 flex justify-end">
                <Button asChild size="sm" variant="outline">
                  <a href={item.url} target="_blank" rel="noreferrer">
                    <span>원문 보기</span>
                    <ExternalLink className="h-3.5 w-3.5" />
                  </a>
                </Button>
              </div>
            </CardContent>
          </Card>
        ))}
      </div>
    </div>
  );
}
