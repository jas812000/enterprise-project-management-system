import type { ButtonHTMLAttributes, InputHTMLAttributes, ReactNode } from 'react';
export type ButtonIntent = 'primary' | 'secondary' | 'success' | 'danger' | 'warning' | 'plain';
type ButtonProps = ButtonHTMLAttributes<HTMLButtonElement> & {
  intent?: ButtonIntent;
  pending?: boolean;
  saved?: boolean;
  pendingLabel?: string;
};
export function Button({ intent = 'primary', pending = false, saved = false, pendingLabel, disabled, children, ...props }: ButtonProps) {
  const confirmed = saved && !pending;
  return <button type="button" {...props} data-intent={intent} data-state={pending ? 'pending' : confirmed ? 'saved' : 'idle'}
    aria-busy={pending || undefined} disabled={disabled || pending || confirmed}>
    {confirmed ? <><span aria-hidden="true">✓ </span>Saved</> : pending && pendingLabel ? pendingLabel : children}
  </button>;
}
export function Field({ label, id, ...props }: InputHTMLAttributes<HTMLInputElement> & { label: string; id: string }) { return <div className="field"><label htmlFor={id}>{label}</label><input id={id} {...props} /></div>; }
export function Status({ children, error = false, success = false, warning = false }: { children: ReactNode; error?: boolean; success?: boolean; warning?: boolean }) {
  const tone = error ? 'error' : warning ? 'warning' : success ? 'success' : 'neutral';
  return <p className="epms-feedback" data-tone={tone} role={error || warning ? 'alert' : 'status'}>{children}</p>;
}
export function PageHeading({ children }: { children: ReactNode }) { return <h1>{children}</h1>; }
