import * as React from 'react';
import { Link, useParams } from 'react-router-dom';
import {
  ArrowLeft,
  ChevronLeft,
  ChevronRight,
  Copy,
  ExternalLink,
  Lightbulb,
} from 'lucide-react';
import { api, type ReleaseItem } from '@/lib/api';
import { formatKstDateTime } from '@/lib/utils';
import { Badge, badgeVariantForLabel } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader } from '@/components/ui/card';
import { Skeleton } from '@/components/ui/skeleton';
import { useToast } from '@/components/Toast';

export function ReleaseDetailPage() {
  const { id } = useParams<{ id: string }>();
  const { pushToast } = useToast();
  const [data, setData] = React.useState<ReleaseItem | null>(null);
  const [loading, setLoading] = React.useState(true);
  const [error, setError] = React.useState<string | null>(null);

  React.useEffect(() => {
    if (!id) return;
    let active = true;
    setLoading(true);
    setError(null);
    api
      .getRelease(id)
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
  }, [id]);

  const copyUrl = async () => {
    try {
      await navigator.clipboard.writeText(window.location.href);
      pushToast('릴리스 상세 링크를 복사했습니다.');
    } catch {
      pushToast('클립보드 복사에 실패했습니다.', 'error');
    }
  };

  if (loading) {
    return (
      <Card className="p-6">
        <Skeleton className="h-5 w-32" />
        <Skeleton className="mt-3 h-7 w-2/3" />
        <Skeleton className="mt-5 h-28 w-full" />
      </Card>
    );
  }

  if (error || !data) {
    return (
      <Card className="p-6">
        <p className="text-sm font-medium text-red-500">릴리스 항목을 찾을 수 없습니다.</p>
        <p className="mt-1 text-xs text-muted-foreground">{error}</p>
        <Button asChild size="sm" variant="outline" className="mt-4">
          <Link to="/releases">
            <ArrowLeft className="h-3.5 w-3.5" />
            <span>목록으로</span>
          </Link>
        </Button>
      </Card>
    );
  }

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <Button asChild size="sm" variant="ghost">
          <Link to="/releases">
            <ArrowLeft className="h-3.5 w-3.5" />
            <span>릴리스·보안 목록</span>
          </Link>
        </Button>
        <div className="flex items-center gap-1.5">
          <Button size="sm" variant="outline" onClick={copyUrl}>
            <Copy className="h-3.5 w-3.5" />
            <span>링크 복사</span>
          </Button>
          {data.prev_release && (
            <Button asChild size="sm" variant="outline">
              <Link to={`/releases/${data.prev_release.id}`}>
                <ChevronLeft className="h-3.5 w-3.5" />
                <span>이전</span>
              </Link>
            </Button>
          )}
          {data.next_release && (
            <Button asChild size="sm" variant="outline">
              <Link to={`/releases/${data.next_release.id}`}>
                <span>다음</span>
                <ChevronRight className="h-3.5 w-3.5" />
              </Link>
            </Button>
          )}
        </div>
      </div>

      <Card>
        <CardHeader className="space-y-3 border-b border-zinc-200/70 pb-5 dark:border-zinc-800/80">
          <div className="flex flex-wrap items-center gap-2">
            <Badge variant={badgeVariantForLabel(data.badge)}>{data.badge}</Badge>
            {data.is_breaking && data.badge !== 'Breaking' && (
              <Badge variant="breaking">Breaking</Badge>
            )}
            <span className="text-xs font-medium text-muted-foreground">{data.source_name}</span>
            {data.version_tag && (
              <span className="rounded bg-zinc-100 px-1.5 py-0.5 font-mono text-[11px] dark:bg-zinc-900">
                {data.version_tag}
              </span>
            )}
          </div>
          <h1 className="text-xl font-semibold tracking-tight sm:text-2xl">{data.title}</h1>
          <div className="flex flex-wrap items-center gap-3 text-xs text-muted-foreground tabular-nums">
            <span>발행: {formatKstDateTime(data.published_at)}</span>
            {data.llm_model && (
              <span>
                요약: {data.llm_provider}/{data.llm_model}
              </span>
            )}
          </div>
        </CardHeader>

        <CardContent className="space-y-5 pt-5">
          <section className="space-y-1.5">
            <h2 className="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
              핵심 요약
            </h2>
            <p className="text-sm leading-relaxed text-foreground">{data.summary_ko}</p>
          </section>

          <section className="rounded-lg border border-indigo-500/20 bg-indigo-500/[0.04] p-4 dark:border-indigo-400/20 dark:bg-indigo-500/[0.07]">
            <div className="flex items-center gap-1.5 text-xs font-semibold text-indigo-600 dark:text-indigo-300">
              <Lightbulb className="h-4 w-4" />
              <span>클라우드 엔지니어 운영 인사이트</span>
            </div>
            <p className="mt-1.5 text-xs leading-relaxed text-zinc-700 dark:text-zinc-200">
              {data.engineer_insight}
            </p>
          </section>

          {data.raw_excerpt && (
            <section className="space-y-1.5">
              <h2 className="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
                원문 발췌
              </h2>
              <pre className="max-h-72 overflow-auto whitespace-pre-wrap rounded-lg border border-zinc-200/80 bg-zinc-50 p-3.5 font-mono text-[11px] leading-relaxed text-zinc-700 dark:border-zinc-800 dark:bg-zinc-950 dark:text-zinc-300">
                {data.raw_excerpt}
              </pre>
            </section>
          )}

          <div className="flex justify-end pt-1">
            <Button asChild variant="default" size="sm">
              <a href={data.url} target="_blank" rel="noreferrer">
                <span>공식 원문 열기</span>
                <ExternalLink className="h-3.5 w-3.5" />
              </a>
            </Button>
          </div>
        </CardContent>
      </Card>
    </div>
  );
}
