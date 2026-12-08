import { useTranslation } from 'react-i18next';
import { ScrollView, StyleSheet, Text, View } from 'react-native';
import type { Arrival } from '@/api/types';
import { useTheme } from '@/theme';
import { EtaText } from '../EtaText';
import { LiveDot } from '../LiveDot';
import { RouteBadge } from '../RouteBadge';

/** Următoarele sosiri, compact, pe orizontală (în cardurile de pe hartă). */
export function ArrivalChips({ arrivals, max = 4 }: { arrivals: Arrival[] | undefined; max?: number }) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  if (!arrivals) return <View style={{ height: 52 }} />;
  if (!arrivals.length) return <Text style={[typography.caption, { color: colors.textMuted }]}>{t('map.noArrivalsSoon')}</Text>;
  return (
    <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: spacing.sm }}>
      {arrivals.slice(0, max).map((a) => (
        <View
          key={`${a.tripId}-${a.source}`}
          style={[styles.chip, { backgroundColor: colors.surfaceMuted, borderRadius: radius.md, padding: spacing.sm, gap: spacing.sm }]}>
          <RouteBadge shortName={a.routeShortName} color={a.routeColor} textColor={a.routeTextColor} size="sm" />
          <EtaText etaSec={a.etaSec} source={a.source} distanceM={a.distanceM} compact />
          {a.source === 'gps' && <LiveDot color={colors.live} size={6} />}
        </View>
      ))}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  chip: { flexDirection: 'row', alignItems: 'center' },
});
