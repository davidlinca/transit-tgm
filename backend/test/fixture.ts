/**
 * GTFS sintetic pentru teste (NU sunt date reale Transport Local).
 * Linia T1: dus-întors pe aceeași stradă, cu aceleași stații în ambele sensuri (testează traseele care se suprapun).
 * Linia T2: două direcții separate, cu shape-uri proprii.
 */
import AdmZip from 'adm-zip';

const csv = (rows: (string | number)[][]) => rows.map((r) => r.join(',')).join('\n') + '\n';
const hms = (s: number) => [Math.floor(s / 3600), Math.floor((s % 3600) / 60), s % 60].map((x) => String(x).padStart(2, '0')).join(':');

export function buildFixtureZip(): Buffer {
  const zip = new AdmZip();
  const base = { lat: 46.5425, lon: 24.5575 };
  const stops: (string | number)[][] = [['stop_id', 'stop_code', 'stop_name', 'stop_lat', 'stop_lon']];
  const nStops = 8;
  const stepLon = 0.0065; // ~500 m
  for (let i = 0; i < nStops; i++) stops.push([`A${i}`, `A${i}`, `Stația A${i}`, base.lat, +(base.lon + i * stepLon).toFixed(6)]);
  for (let i = 0; i < 5; i++) stops.push([`B${i}`, `B${i}`, `Stația B${i}`, +(base.lat + 0.004 * (i + 1)).toFixed(6), base.lon]);

  const shapes: (string | number)[][] = [['shape_id', 'shape_pt_lat', 'shape_pt_lon', 'shape_pt_sequence']];
  // T1: dus și întors pe aceeași linie
  let seq = 0;
  for (let i = 0; i < nStops; i++) shapes.push(['S_T1', base.lat, +(base.lon + i * stepLon).toFixed(6), seq++]);
  for (let i = nStops - 2; i >= 0; i--) shapes.push(['S_T1', base.lat, +(base.lon + i * stepLon).toFixed(6), seq++]);
  // T2: A0 → B4 și înapoi
  const t2pts = [[base.lat, base.lon], ...[0, 1, 2, 3, 4].map((i) => [base.lat + 0.004 * (i + 1), base.lon])];
  t2pts.forEach((p, i) => shapes.push(['S_T2_0', ...p, i]));
  [...t2pts].reverse().forEach((p, i) => shapes.push(['S_T2_1', ...p, i]));

  const trips: (string | number)[][] = [['route_id', 'service_id', 'trip_id', 'trip_headsign', 'direction_id', 'shape_id']];
  const stopTimes: (string | number)[][] = [['trip_id', 'arrival_time', 'departure_time', 'stop_id', 'stop_sequence']];

  for (let start = 5 * 3600; start <= 24 * 3600 + 30 * 60; start += 10 * 60) {
    const id = `T1_${hms(start)}`;
    trips.push(['T1', 'ZILNIC', id, 'Stația A0', 0, 'S_T1']);
    const seqStops = [...Array(nStops).keys()].map((i) => `A${i}`).concat([...Array(nStops - 1).keys()].reverse().map((i) => `A${i}`));
    seqStops.forEach((s, k) => {
      const t = start + k * 90;
      stopTimes.push([id, hms(t), hms(t + (k === 0 ? 0 : 15)), s, k + 1]);
    });
  }
  for (let start = 5 * 3600 + 300; start <= 23 * 3600; start += 15 * 60) {
    for (const dir of [0, 1]) {
      const id = `T2_${dir}_${hms(start)}`;
      const list = dir === 0 ? ['A0', 'B0', 'B1', 'B2', 'B3', 'B4'] : ['B4', 'B3', 'B2', 'B1', 'B0', 'A0'];
      trips.push(['T2', 'ZILNIC', id, dir === 0 ? 'Stația B4' : 'Stația A0', dir, `S_T2_${dir}`]);
      // a treia stație fără oră (non-timepoint) → testează interpolarea
      list.forEach((s, k) => stopTimes.push([id, k === 2 ? '' : hms(start + k * 80), k === 2 ? '' : hms(start + k * 80), s, k + 1]));
    }
  }

  zip.addFile('agency.txt', Buffer.from(csv([['agency_id', 'agency_name', 'agency_url', 'agency_timezone'], ['TEST', 'Agenție test', 'https://example.com', 'Europe/Bucharest']])));
  zip.addFile('routes.txt', Buffer.from(csv([
    ['route_id', 'route_short_name', 'route_long_name', 'route_type', 'route_color', 'route_text_color'],
    ['T1', 'T1', 'Linie test dus-întors', 3, 'E63946', 'FFFFFF'],
    ['T2', 'T2', 'Linie test nord', 3, '1D3557', 'FFFFFF'],
  ])));
  zip.addFile('stops.txt', Buffer.from('﻿' + csv(stops)));
  zip.addFile('shapes.txt', Buffer.from(csv(shapes)));
  zip.addFile('trips.txt', Buffer.from(csv(trips)));
  zip.addFile('stop_times.txt', Buffer.from(csv(stopTimes)));
  zip.addFile('calendar.txt', Buffer.from(csv([
    ['service_id', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday', 'start_date', 'end_date'],
    ['ZILNIC', 1, 1, 1, 1, 1, 1, 1, '20260101', '20271231'],
  ])));
  return zip.toBuffer();
}
