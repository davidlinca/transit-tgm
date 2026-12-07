import { buildServer } from './api/server.js';
import { Collector } from './collector/index.js';
import { config } from './config.js';
import { getDb } from './db.js';
import { EtaEngine } from './eta/index.js';
import { importGtfs } from './gtfs/import.js';
import { GtfsRepo } from './gtfs/repo.js';
import { MockSource } from './sources/mock.js';
import { SupabaseSource } from './sources/supabase.js';
import { TransportLocalSource } from './sources/transportlocal.js';
import type { LiveSource } from './sources/types.js';

async function main() {
  const db = getDb();
  const repo = new GtfsRepo(db);

  if (!repo.hasData()) {
    console.log('Nu există date GTFS – le import acum…');
    const s = await importGtfs(db);
    console.log(`GTFS importat: ${s.routes} linii, ${s.stops} stații, ${s.trips} curse.`);
    repo.reset();
  }

  const source: LiveSource =
    config.source === 'mock' ? new MockSource(repo) : config.source === 'supabase' ? new SupabaseSource() : new TransportLocalSource();
  const collector = new Collector(db, source, config.source !== 'supabase');
  const eta = new EtaEngine(repo);
  collector.onUpdate((v) => eta.update(v));
  collector.start();

  const app = buildServer({ repo, collector, eta });
  await app.listen({ port: config.port, host: config.host });
  console.log(`\nTransit TGM API pornit pe portul ${config.port} (sursă: ${source.name}, citire la ${config.pollVehiclesMs / 1000} s)`);

  const shutdown = async () => {
    collector.stop();
    await app.close();
    db.close();
    process.exit(0);
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
