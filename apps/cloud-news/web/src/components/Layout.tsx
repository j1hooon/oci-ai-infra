import * as React from 'react';
import { Link, NavLink } from 'react-router-dom';
import { Moon, Radio, ShieldAlert, Sun, Newspaper } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { cn } from '@/lib/utils';

export function Layout({ children }: { children: React.ReactNode }) {
  const [dark, setDark] = React.useState<boolean>(() =>
    typeof document !== 'undefined' ? document.documentElement.classList.contains('dark') : true
  );

  const toggleTheme = () => {
    const next = !dark;
    setDark(next);
    document.documentElement.classList.toggle('dark', next);
    localStorage.setItem('cloud-news-theme', next ? 'dark' : 'light');
  };

  const navLinkClass = ({ isActive }: { isActive: boolean }) =>
    cn(
      'inline-flex items-center gap-1.5 rounded-md px-2.5 py-1.5 text-xs font-medium transition-colors duration-150',
      isActive
        ? 'bg-zinc-100 text-zinc-950 dark:bg-zinc-800/90 dark:text-zinc-50'
        : 'text-zinc-600 hover:bg-zinc-100/70 hover:text-zinc-900 dark:text-zinc-400 dark:hover:bg-zinc-900 dark:hover:text-zinc-100'
    );

  return (
    <div className="min-h-screen bg-background text-foreground">
      <header className="sticky top-0 z-30 border-b border-zinc-200/80 bg-background/85 backdrop-blur-md dark:border-zinc-800/90">
        <div className="mx-auto flex h-14 max-w-5xl items-center justify-between px-4 sm:px-6">
          <div className="flex items-center gap-5">
            <Link to="/" className="flex items-center gap-2 text-sm font-semibold tracking-tight">
              <span className="flex h-6 w-6 items-center justify-center rounded-md border border-indigo-500/30 bg-indigo-500/10 text-indigo-600 dark:text-indigo-400">
                <Radio className="h-3.5 w-3.5" />
              </span>
              <span>Cloud Signal</span>
            </Link>
            <nav className="flex items-center gap-1">
              <NavLink to="/" end className={navLinkClass}>
                <Newspaper className="h-3.5 w-3.5" />
                <span>브리핑</span>
              </NavLink>
              <NavLink to="/releases" className={navLinkClass}>
                <ShieldAlert className="h-3.5 w-3.5" />
                <span>릴리스·보안</span>
              </NavLink>
            </nav>
          </div>
          <div className="flex items-center gap-2">
            <span className="hidden text-[11px] text-muted-foreground sm:inline">
              news.j1hoon.store
            </span>
            <Button
              variant="ghost"
              size="icon"
              onClick={toggleTheme}
              aria-label="테마 전환"
              title="다크/라이트 모드 전환"
            >
              {dark ? <Sun className="h-4 w-4" /> : <Moon className="h-4 w-4" />}
            </Button>
          </div>
        </div>
      </header>

      <main className="mx-auto max-w-5xl px-4 py-6 sm:px-6 sm:py-8">{children}</main>

      <footer className="mt-12 border-t border-zinc-200/80 py-6 dark:border-zinc-800/80">
        <div className="mx-auto flex max-w-5xl flex-col gap-1 px-4 text-xs text-muted-foreground sm:flex-row sm:items-center sm:justify-between sm:px-6">
          <span>OCI Osaka Always Free · Track A (6h) &amp; Track B (08:00 KST)</span>
          <span className="tabular-nums">13 Curated Feeds · Zero-Noise Signal</span>
        </div>
      </footer>
    </div>
  );
}
