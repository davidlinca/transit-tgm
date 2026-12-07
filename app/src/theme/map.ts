/**
 * Stilul hărții vectoriale (MapLibre + OpenFreeMap, date © OpenStreetMap, schema OpenMapTiles).
 * Gratuit, fără cheie API, uz comercial permis; atribuirea o afișează MapLibre automat.
 *
 * Stiluri disponibile: liberty, bright, positron, dark, fiord.
 * Poți crea un stil propriu în Maputnik (https://maputnik.github.io) pornind de la unul dintre ele
 * și pui aici URL-ul fișierului style.json.
 */
export const MAP_STYLE_URL = {
  light: 'https://tiles.openfreemap.org/styles/liberty',
  dark: 'https://tiles.openfreemap.org/styles/dark',
};

export const MAP_CAMERA = {
  initialZoom: 13,
  /** Înclinarea camerei în modul 3D (grade). */
  pitch3d: 60,
  /** Zoom minim în 3D, ca să se vadă clădirile. */
  zoom3d: 16,
  /** Sub acest zoom nu mai arătăm stațiile (prea multe). */
  stopsMinZoom: 14.5,
};

/** Culoarea clădirilor 3D pe stilul întunecat (Liberty are deja clădiri 3D în stil). */
export const DARK_BUILDINGS_COLOR = '#2A3440';
