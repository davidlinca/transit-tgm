import { useEffect, useState } from 'react';

/**
 * Markerele personalizate se „fotografiază” o dată pentru performanță (tracksViewChanges=false).
 * Le lăsăm să se redeseneze scurt la montare și când li se schimbă aspectul, altfel pe Android pot apărea goale.
 */
export function useTrackChanges(...deps: unknown[]) {
  const [track, setTrack] = useState(true);
  useEffect(() => {
    setTrack(true);
    const id = setTimeout(() => setTrack(false), 600);
    return () => clearTimeout(id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  return track;
}
