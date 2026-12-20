import * as React from 'react';
import { cva, type VariantProps } from 'class-variance-authority';
import { cn } from '@/lib/utils';

const badgeVariants = cva(
  'inline-flex items-center gap-1 rounded-md border px-2 py-0.5 text-xs font-medium tracking-tight transition-colors duration-150',
  {
    variants: {
      variant: {
        default:
          'border-zinc-200 bg-zinc-100/80 text-zinc-700 dark:border-zinc-800 dark:bg-zinc-900 dark:text-zinc-300',
        accent:
          'border-indigo-500/30 bg-indigo-500/10 text-indigo-600 dark:border-indigo-400/30 dark:bg-indigo-500/15 dark:text-indigo-300',
        security:
          'border-red-500/30 bg-red-500/10 text-red-600 dark:border-red-400/30 dark:bg-red-500/15 dark:text-red-300',
        breaking:
          'border-amber-500/30 bg-amber-500/10 text-amber-700 dark:border-amber-400/30 dark:bg-amber-500/15 dark:text-amber-300',
        outline: 'border-zinc-200 text-zinc-600 dark:border-zinc-800 dark:text-zinc-400',
      },
    },
    defaultVariants: {
      variant: 'default',
    },
  }
);

export interface BadgeProps
  extends React.HTMLAttributes<HTMLSpanElement>,
    VariantProps<typeof badgeVariants> {}

export function Badge({ className, variant, ...props }: BadgeProps) {
  return <span className={cn(badgeVariants({ variant }), className)} {...props} />;
}

export function badgeVariantForLabel(label: string): BadgeProps['variant'] {
  const lower = label.toLowerCase();
  if (lower === 'security') return 'security';
  if (lower === 'breaking') return 'breaking';
  if (lower === 'cloud' || lower === 'infra' || lower === 'ai') return 'accent';
  return 'default';
}
