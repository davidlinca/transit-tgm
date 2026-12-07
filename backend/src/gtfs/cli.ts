/**
 * Import GTFS din linia de comandă.
 *   npm run gtfs:import                 → descarcă de pe live.transportlocal.ro
 *   npm run gtfs:import -- ./gtfs.zip   → dintr-un fișier local
 */
import { getDb } from '../db.js';
import { importGtfs } from './import.js';

const source = process.argv[2];
const db = getDb();
console.log(`Import GTFS din ${source ?? 'sursa implicită'}…`);
importGtfs(db, source)
  .then((s) => {
    console.log(`Gata în ${s.ms} ms: ${s.routes} linii, ${s.stops} stații, ${s.trips} curse, ${s.stopTimes} opriri, ${s.shapes} trasee.`);
  })
  .catch((err) => {
    console.error('Import eșuat:', err.message);
    process.exit(1);
  });
