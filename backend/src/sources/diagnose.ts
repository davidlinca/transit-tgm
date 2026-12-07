/**
 * Diagnostic pentru sursa live: `npm run debug:source`
 * Încearcă fiecare variantă de antete pe journeys.json și alerts.json și arată ce răspunde serverul.
 */
import { config } from '../config.js';
import { HEADER_MODES } from './transportlocal.js';

for (const path of ['/journeys.json', '/alerts.json']) {
  for (const mode of HEADER_MODES) {
    const url = `${config.baseUrl}${path}`;
    try {
      const res = await fetch(url, { headers: mode.headers(config.baseUrl), signal: AbortSignal.timeout(10_000) });
      const text = await res.text();
      let summary = '';
      try {
        const j = JSON.parse(text);
        summary = Array.isArray(j?.journeys) ? `${j.journeys.length} vehicule` : `JSON ok (${Array.isArray(j) ? j.length + ' elemente' : Object.keys(j ?? {}).join(', ')})`;
      } catch {
        summary = `nu e JSON: ${JSON.stringify(text.slice(0, 100))}`;
      }
      console.log(`${path} [${mode.name}] → HTTP ${res.status}, ${res.headers.get('content-type') ?? '–'}, ${text.length} caractere – ${summary}`);
    } catch (e) {
      console.log(`${path} [${mode.name}] → eroare: ${(e as Error).message}`);
    }
  }
}
