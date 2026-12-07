import type { ColorValue } from 'react-native';
import { Icon } from './Icon';

const MAP = {
  map: ['map', 'mapOutline'],
  stops: ['stops', 'stopsOutline'],
  settings: ['settings', 'settingsOutline'],
} as const;

export function TabIcon({ name, color, focused }: { name: keyof typeof MAP; color: ColorValue; focused: boolean }) {
  return <Icon name={MAP[name][focused ? 0 : 1]} size={24} color={color} />;
}
