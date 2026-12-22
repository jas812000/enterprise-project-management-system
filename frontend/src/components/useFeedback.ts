import { useCallback, useEffect, useState } from 'react';

export function useFeedback() {
  const [feedback, setFeedback] = useState({ message: '', sequence: 0 });
  const report = useCallback((message: string) => {
    setFeedback(previous => ({ message, sequence: previous.sequence + 1 }));
  }, []);
  useEffect(() => {
    if (!feedback.message) return;
    const timer = window.setTimeout(() => setFeedback(previous => ({ ...previous, message: '' })), 5000);
    return () => window.clearTimeout(timer);
  }, [feedback]);
  return [feedback.message, report] as const;
}
