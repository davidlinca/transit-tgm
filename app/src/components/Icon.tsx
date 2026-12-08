import Ionicons from '@expo/vector-icons/Ionicons';
import type { ComponentProps } from 'react';
import type { ColorValue } from 'react-native';

/**
 * Un singur loc pentru iconițe. Azi: Ionicons. Dacă treci pe alt set (ex. SVG-uri din Figma),
 * schimbi doar acest fișier și maparea din ICONS.
 */
const ICONS = {
  map: 'map',
  mapOutline: 'map-outline',
  stops: 'location',
  stopsOutline: 'location-outline',
  settings: 'settings',
  settingsOutline: 'settings-outline',
  bus: 'bus',
  locate: 'navigate',
  close: 'close',
  chevron: 'chevron-forward',
  walk: 'walk',
  time: 'time-outline',
  warning: 'alert-circle',
  wifiOff: 'cloud-offline-outline',
  empty: 'moon-outline',
  language: 'language',
  server: 'server-outline',
  info: 'information-circle-outline',
  search: 'search',
  back: 'chevron-back',
  route: 'git-commit-outline',
} as const satisfies Record<string, ComponentProps<typeof Ionicons>['name']>;

export type IconName = keyof typeof ICONS;

export function Icon({ name, size = 20, color }: { name: IconName; size?: number; color: ColorValue }) {
  return <Ionicons name={ICONS[name]} size={size} color={color as string} />;
}
