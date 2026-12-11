import type { ButtonHTMLAttributes, InputHTMLAttributes, ReactNode } from 'react';
export function Button(props: ButtonHTMLAttributes<HTMLButtonElement>) { return <button type="button" {...props} />; }
export function Field({ label, id, ...props }: InputHTMLAttributes<HTMLInputElement> & { label: string; id: string }) { return <div className="field"><label htmlFor={id}>{label}</label><input id={id} {...props} /></div>; }
export function Status({ children, error = false }: { children: ReactNode; error?: boolean }) { return <p role={error ? 'alert' : 'status'}>{children}</p>; }
export function PageHeading({ children }: { children: ReactNode }) { return <h1>{children}</h1>; }
