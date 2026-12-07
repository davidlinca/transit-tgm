import assert from "node:assert/strict";
import { buildCalendar, buildSchedule, parseTime } from "./schedule.ts";

assert.equal(parseTime("24:30:00"), 88200);
const stops = new Map(Object.entries({
  A: { stop_id: "A", stop_lat: "46.54", stop_lon: "24.550" },
  B: { stop_id: "B", stop_lat: "46.54", stop_lon: "24.556" },
  C: { stop_id: "C", stop_lat: "46.54", stop_lon: "24.562" },
}));
const shapes = new Map([["S", [[24.55, 46.54], [24.562, 46.54]] as [number, number][]]]);
const trips = [1, 2].map((i) => ({ trip_id: `T${i}`, route_id: "R", service_id: "W", shape_id: "S", direction_id: "0", trip_headsign: "C" }));
const st = (t: string, seq: number, stop: string, time: string) => ({ trip_id: t, stop_sequence: String(seq), stop_id: stop, arrival_time: time, departure_time: time });
const res = buildSchedule(trips, [st("T1", 1, "A", "08:00:00"), st("T1", 2, "B", ""), st("T1", 3, "C", "08:10:00"),
  st("T2", 1, "A", "09:00:00"), st("T2", 2, "B", ""), st("T2", 3, "C", "09:10:00")], stops as any, shapes);
assert.equal(res.patterns, 1, "un singur tipar pentru două curse identice");
const t1 = res.stRows.filter((r) => r[0] === "T1");
assert.equal(t1[1][3], 8 * 3600 + 300, "ora interpolată la jumătatea distanței");
assert.ok(t1[1][5] > 400 && t1[1][5] < 520, `distanța pe traseu ${t1[1][5]}`);
assert.deepEqual(t1.map((r) => r[6]), [false, false, true]);
assert.equal(res.tripRows[0].start_sec, 28800);
const cal = buildCalendar([{ service_id: "W", monday: "1", tuesday: "1", wednesday: "1", thursday: "1", friday: "1", saturday: "0", sunday: "0", start_date: "20260101", end_date: "20261231" }], []);
assert.deepEqual(cal.calendar[0].days, [true, true, true, true, true, false, false]);
assert.equal(cal.calendar[0].start_date, "2026-01-01");
console.log("toate testele de orar au trecut");
