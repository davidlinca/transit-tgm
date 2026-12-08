import { useEffect, useRef, useState } from 'react';
import { api } from '@/api/client';
import type { Vehicle } from '@/api/types';
import { MotionEngine } from '@/utils/motion';

/**
 * Autobuzele afișate pe hartă: merg pe traseu, cu poziția prezisă „acum” (vezi utils/motion.ts).
 * Traseele se încarcă o singură dată, la nevoie, din backend.
 */
export function useAnimatedVehicles(vehicles: Vehicle[], fps = 15): Vehicle[] {
  const engine = useRef(new MotionEngine());
  const latest = useRef(new Map<string, Vehicle>());
  const loading = useRef(new Set<string>());
  const profiles = useRef(new Map<string, [number, number, number][]>());
  const [frame, setFrame] = useState<Vehicle[]>([]);

  // Profilul de mers (viteza pe porțiuni + oprirea în stații): autobuzele apar „acum”, nu cu 18 s în urmă.
  // Se reîncarcă la 10 min, pentru că depinde de intervalul orar. Fără el, motorul folosește redarea cu întârziere.
  useEffect(() => {
    const load = () =>
      api
        .motionProfiles()
        .then((list) => {
          for (const p of list) {
            profiles.current.set(p.shapeId, p.stops);
            engine.current.setProfile(p.shapeId, p.stops);
          }
        })
        .catch(() => {});
    load();
    const id = setInterval(load, 10 * 60_000);
    return () => clearInterval(id);
  }, []);

  useEffect(() => {
    const e = engine.current;
    const seen = new Set<string>();
    for (const v of vehicles) {
      seen.add(v.id);
      latest.current.set(v.id, v);
      const shapeId = v.shapeId;
      if (shapeId && !e.hasShape(shapeId) && !loading.current.has(shapeId)) {
        loading.current.add(shapeId);
        api
          .shape(shapeId)
          .then((s) => {
            e.addShape(shapeId, s.coordinates.map((c) => [c.longitude, c.latitude] as [number, number]), v.routeId);
            const stops = profiles.current.get(shapeId);
            if (stops) e.setProfile(shapeId, stops); // profilul a venit înaintea traseului
          })
          .catch(() => {});
      }
      e.update({
        id: v.id,
        lon: v.lon,
        lat: v.lat,
        gpsTime: Date.parse(v.timestamp),
        speedKmh: v.speed,
        bearing: v.bearing,
        shapeId: shapeId && e.hasShape(shapeId) ? shapeId : null,
        routeId: v.routeId,
      });
    }
    for (const id of e.ids()) if (!seen.has(id)) {
      e.remove(id);
      latest.current.delete(id);
    }
  }, [vehicles]);

  useEffect(() => {
    const id = setInterval(() => {
      const positions = engine.current.frame();
      const out: Vehicle[] = [];
      for (const [vid, p] of positions) {
        const v = latest.current.get(vid);
        if (v) out.push({ ...v, lat: p.lat, lon: p.lon, bearing: p.bearing });
      }
      setFrame(out);
    }, 1000 / fps);
    return () => clearInterval(id);
  }, [fps]);

  return frame;
}
