import * as React from 'react';
import { CheckCircle2, AlertCircle } from 'lucide-react';
import { cn } from '@/lib/utils';

interface ToastItem {
  id: number;
  message: string;
  tone: 'info' | 'error';
}

interface ToastContextValue {
  pushToast: (message: string, tone?: 'info' | 'error') => void;
}

const ToastContext = React.createContext<ToastContextValue>({
  pushToast: () => undefined,
});

export function useToast() {
  return React.useContext(ToastContext);
}

export function ToastProvider({ children }: { children: React.ReactNode }) {
  const [items, setItems] = React.useState<ToastItem[]>([]);
  const nextId = React.useRef(1);

  const pushToast = React.useCallback((message: string, tone: 'info' | 'error' = 'info') => {
    const id = nextId.current++;
    setItems((prev) => [...prev.slice(-2), { id, message, tone }]);
    window.setTimeout(() => {
      setItems((prev) => prev.filter((item) => item.id !== id));
    }, 2800);
  }, []);

  return (
    <ToastContext.Provider value={{ pushToast }}>
      {children}
      <div
        aria-live="polite"
        className="pointer-events-none fixed bottom-4 right-4 z-50 flex flex-col gap-2"
      >
        {items.map((item) => (
          <div
            key={item.id}
            className={cn(
              'pointer-events-auto flex items-center gap-2 rounded-lg border px-3.5 py-2.5 text-xs font-medium transition-all duration-150',
              item.tone === 'error'
                ? 'border-red-500/30 bg-red-950/90 text-red-100'
                : 'border-zinc-200 bg-surface text-foreground dark:border-zinc-800 dark:bg-zinc-900'
            )}
          >
            {item.tone === 'error' ? (
              <AlertCircle className="h-3.5 w-3.5 shrink-0 text-red-400" />
            ) : (
              <CheckCircle2 className="h-3.5 w-3.5 shrink-0 text-indigo-500 dark:text-indigo-400" />
            )}
            <span>{item.message}</span>
          </div>
        ))}
      </div>
    </ToastContext.Provider>
  );
}
