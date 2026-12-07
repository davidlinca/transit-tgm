/**
 * Design tokens – AICI intră designul tău.
 * Componentele nu folosesc culori/mărimi „hardcodate”, doar valorile de aici (prin useTheme()).
 * Poți înlocui valorile cu cele din Figma fără să atingi logica.
 */
import type { TextStyle } from 'react-native';

export const palette = {
  brand: '#0F766E',
  brandStrong: '#115E59',
  brandSoft: '#CCFBF1',
  live: '#16A34A',
  schedule: '#64748B',
  warning: '#D97706',
  danger: '#DC2626',
  white: '#FFFFFF',
  black: '#000000',
};

export const lightColors = {
  background: '#F4F6F8',
  surface: '#FFFFFF',
  surfaceMuted: '#EEF2F5',
  surfaceGlass: 'rgba(255,255,255,0.94)',
  border: '#E3E8EE',
  text: '#0F172A',
  textMuted: '#64748B',
  textInverse: '#FFFFFF',
  primary: palette.brand,
  primarySoft: palette.brandSoft,
  primaryText: palette.white,
  live: palette.live,
  liveSurface: '#DCFCE7',
  schedule: palette.schedule,
  scheduleSurface: '#F1F5F9',
  late: palette.warning,
  lateSurface: '#FEF3C7',
  danger: palette.danger,
  routeFallback: palette.brand,
  mapStop: '#0F172A',
  shadow: '#0F172A',
};

export type ColorTokens = typeof lightColors;

export const darkColors: ColorTokens = {
  background: '#0B1015',
  surface: '#151C24',
  surfaceMuted: '#1E2731',
  surfaceGlass: 'rgba(21,28,36,0.94)',
  border: '#27323E',
  text: '#F1F5F9',
  textMuted: '#94A3B8',
  textInverse: '#0F172A',
  primary: '#2DD4BF',
  primarySoft: '#134E4A',
  primaryText: '#042F2E',
  live: '#4ADE80',
  liveSurface: '#14321F',
  schedule: '#94A3B8',
  scheduleSurface: '#1E2731',
  late: '#FBBF24',
  lateSurface: '#3A2A08',
  danger: '#F87171',
  routeFallback: '#2DD4BF',
  mapStop: '#E2E8F0',
  shadow: '#000000',
};

export const spacing = { xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32 } as const;

export const radius = { sm: 6, md: 12, lg: 18, xl: 24, pill: 999 } as const;

/**
 * Fonturi (încărcate în src/app/_layout.tsx). Pentru alt font: instalează-l cu
 * `npm i @expo-google-fonts/<font>`, încarcă-l în _layout și schimbă numele de aici.
 */
export const fonts = {
  regular: 'Inter_400Regular',
  medium: 'Inter_500Medium',
  semibold: 'Inter_600SemiBold',
  bold: 'Inter_700Bold',
  extrabold: 'Inter_800ExtraBold',
};

// Cu fonturi personalizate nu setăm fontWeight – greutatea vine din familia aleasă.
export const typography = {
  display: { fontSize: 28, lineHeight: 34, fontFamily: fonts.extrabold, letterSpacing: -0.5 },
  title: { fontSize: 22, lineHeight: 28, fontFamily: fonts.bold, letterSpacing: -0.3 },
  heading: { fontSize: 17, lineHeight: 22, fontFamily: fonts.semibold },
  body: { fontSize: 15, lineHeight: 20, fontFamily: fonts.regular },
  bodyStrong: { fontSize: 15, lineHeight: 20, fontFamily: fonts.semibold },
  caption: { fontSize: 12, lineHeight: 16, fontFamily: fonts.medium },
  overline: { fontSize: 11, lineHeight: 14, fontFamily: fonts.semibold, letterSpacing: 0.8, textTransform: 'uppercase' },
  eta: { fontSize: 24, lineHeight: 28, fontFamily: fonts.extrabold, letterSpacing: -0.5 },
  etaUnit: { fontSize: 12, lineHeight: 14, fontFamily: fonts.semibold },
  badge: { fontSize: 13, lineHeight: 16, fontFamily: fonts.bold },
} satisfies Record<string, TextStyle>;

/** Umbre (iOS + Android). */
export const elevation = {
  card: { shadowOpacity: 0.08, shadowRadius: 12, shadowOffset: { width: 0, height: 4 }, elevation: 3 },
  floating: { shadowOpacity: 0.16, shadowRadius: 18, shadowOffset: { width: 0, height: 6 }, elevation: 8 },
} as const;
