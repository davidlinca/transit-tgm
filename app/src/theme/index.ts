import { useColorScheme } from 'react-native';
import { darkColors, elevation, lightColors, radius, spacing, typography } from './tokens';

export * from './tokens';

export function useTheme() {
  const scheme = useColorScheme();
  const dark = scheme === 'dark';
  const colors = dark ? darkColors : lightColors;
  const shadow = (kind: keyof typeof elevation) => ({ shadowColor: colors.shadow, ...elevation[kind] });
  return { dark, colors, spacing, radius, typography, shadow };
}

export type Theme = ReturnType<typeof useTheme>;
