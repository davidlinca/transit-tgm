import { StyleSheet, Text, View } from 'react-native';
import { useTheme } from '@/theme';

interface Props {
  shortName: string;
  color?: string | null;
  textColor?: string | null;
  size?: 'sm' | 'md' | 'lg';
}

const SIZES = {
  sm: { minWidth: 26, height: 20, px: 5, font: 11, r: 6 },
  md: { minWidth: 40, height: 30, px: 8, font: 14, r: 9 },
  lg: { minWidth: 48, height: 40, px: 10, font: 17, r: 12 },
};

/** Eticheta cu numărul liniei, în culoarea liniei din GTFS. */
export function RouteBadge({ shortName, color, textColor, size = 'md' }: Props) {
  const { colors, typography } = useTheme();
  const s = SIZES[size];
  return (
    <View
      style={[
        styles.badge,
        { backgroundColor: color ?? colors.routeFallback, borderRadius: s.r, minWidth: s.minWidth, height: s.height, paddingHorizontal: s.px },
      ]}>
      <Text style={[typography.badge, { color: textColor ?? '#FFFFFF', fontSize: s.font, lineHeight: s.font + 3 }]} numberOfLines={1}>
        {shortName}
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  badge: { alignItems: 'center', justifyContent: 'center' },
});
