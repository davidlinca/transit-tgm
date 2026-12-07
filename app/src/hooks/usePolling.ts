import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

export interface PollingState<T> {
  data: T | undefined;
  error: Error | undefined;
  loading: boolean;
  refreshing: boolean;
  refresh: () => void;
}

/**
 * Încarcă date și le reîmprospătează la un interval. Se oprește când aplicația e în fundal.
 * `key` = null → nu încarcă nimic (ex. încă nu avem locația).
 */
export function usePolling<T>(
  key: string | null,
  fetcher: (signal: AbortSignal, key: string) => Promise<T>,
  intervalMs: number,
): PollingState<T> {
  const [data, setData] = useState<T>();
  const [error, setError] = useState<Error>();
  const [loading, setLoading] = useState(key !== null);
  const [refreshing, setRefreshing] = useState(false);
  const fetcherRef = useRef(fetcher);
  useEffect(() => {
    fetcherRef.current = fetcher;
  });
  const [tick, setTick] = useState(0);

  const refresh = useCallback(() => {
    setRefreshing(true);
    setTick((t) => t + 1);
  }, []);

  useEffect(() => {
    if (key === null) return;
    let active = true;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let controller: AbortController | undefined;

    const run = async () => {
      if (!active) return;
      controller = new AbortController();
      try {
        // Cheia e transmisă explicit: fetcher-ul nu depinde de valori „vechi” din randări anterioare.
        const result = await fetcherRef.current(controller.signal, key);
        if (!active) return;
        setData(result);
        setError(undefined);
      } catch (e) {
        if (!active || (e as Error).name === 'AbortError') return;
        setError(e as Error);
      } finally {
        if (active) {
          setLoading(false);
          setRefreshing(false);
          timer = setTimeout(run, intervalMs);
        }
      }
    };

    void run();
    const sub = AppState.addEventListener('change', (state) => {
      clearTimeout(timer);
      if (state === 'active') void run();
    });

    return () => {
      active = false;
      clearTimeout(timer);
      controller?.abort();
      sub.remove();
    };
  }, [key, intervalMs, tick]);

  return { data, error, loading, refreshing, refresh };
}
