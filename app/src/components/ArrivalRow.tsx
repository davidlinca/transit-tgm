import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import type { Arrival } from '@/api/types';
import { useTheme } from '@/theme';
import { formatDelay } from '@/utils/format';
import { EtaText } from './EtaText';
import { RouteBadge } from './RouteBadge';
import { SourceBadge } from './SourceBadge';

/** Un rând din lista de sosiri a unei stații. Cu `onPress` (sosire live), rândul duce la autobuz pe hartă. */
export function ArrivalRow({ arrival, onPress }: { arrival: Arrival; onPress?: () => void }) {
  const { t } = useTranslation();
  const { colors, spacing, typography } = useTheme();
  const live = arrival.source === 'gps';
  const late = live && (arrival.delayMin ?? 0) >= 2;
  return (
    <Pressable
      onPress={onPress}
      disabled={!onPress}
      accessibilityRole={onPress ? 'button' : undefined}
      accessibilityHint={onPress ? t('stop.showBus') : undefined}
      style={({ pressed }) => [styles.row, { paddingVertical: spacing.md, paddingHorizontal: spacing.lg, gap: spacing.md,
        opacity: arrival.source === 'neconfirmat' ? 0.55 : pressed ? 0.7 : 1 }]}>
      <RouteBadge shortName={arrival.routeShortName} color={arrival.routeColor} textColor={arrival.routeTextColor} size="lg" />
      <View style={styles.middle}>
        <Text style={[typography.bodyStrong, { color: colors.text }]} numberOfLines={1}>
          {arrival.headsign}
        </Text>
        <View style={[styles.meta, { gap: spacing.sm, marginTop: spacing.xs }]}>
          <SourceBadge source={arrival.source} />
          <Text style={[typography.caption, { color: late ? colors.late : colors.textMuted }]} numberOfLines={1}>
            {live ? formatDelay(arrival.delayMin, t) : t('stop.scheduled', { time: arrival.scheduledTime })}
          </Text>
        </View>
      </View>
      <EtaText etaSec={arrival.etaSec} source={arrival.source} distanceM={arrival.distanceM} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center' },
  middle: { flex: 1 },
  meta: { flexDirection: 'row', alignItems: 'center' },
});
