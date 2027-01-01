import { act, renderHook } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import { useFeedback } from './useFeedback';

it('gives a repeated identical message a fresh five-second display interval', () => {
  vi.useFakeTimers();
  try {
    const { result, unmount } = renderHook(useFeedback);
    expect(result.current[0]).toBe('');
    act(() => result.current[1]('Updated'));
    act(() => { vi.advanceTimersByTime(4000); });
    act(() => result.current[1]('Updated'));
    act(() => { vi.advanceTimersByTime(4999); });
    expect(result.current[0]).toBe('Updated');
    act(() => { vi.advanceTimersByTime(1); });
    expect(result.current[0]).toBe('');
    unmount();
  } finally { vi.useRealTimers(); }
});

it('replaces an earlier message and cancels its old expiration timer', () => {
  vi.useFakeTimers();
  try {
    const { result, unmount } = renderHook(useFeedback);
    act(() => result.current[1]('First'));
    act(() => { vi.advanceTimersByTime(3000); });
    act(() => result.current[1]('Second'));
    act(() => { vi.advanceTimersByTime(2000); });
    expect(result.current[0]).toBe('Second');
    act(() => result.current[1](''));
    expect(result.current[0]).toBe('');
    expect(vi.getTimerCount()).toBe(0);
    unmount();
  } finally { vi.useRealTimers(); }
});

it('cleans up the feedback timer on unmount', () => {
  vi.useFakeTimers();
  try {
    const { result, unmount } = renderHook(useFeedback);
    act(() => result.current[1]('Saved'));
    expect(vi.getTimerCount()).toBe(1);
    unmount();
    expect(vi.getTimerCount()).toBe(0);
  } finally { vi.useRealTimers(); }
});
