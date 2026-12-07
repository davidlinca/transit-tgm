import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import type { NearbyStop } from '@/api/types';
import { useTheme } from '@/theme';
import { formatDistance, walkMinutes } from '@/utils/format';
import { tap } from '@/utils/haptics';
import { Icon } from './Icon';
import { RouteBadge } from './RouteBadge';

/** O stație în lista „Stații în apropiere” (card). */
export function StopRow({ stop, onPress }: { stop: NearbyStop; onPress: () => void }) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography, shadow } = useTheme();
  return (
    <Pressable
      onPress={() => {
        tap();
        onPress();
      }}
      style={({ pressed }) => [
        styles.card,
        shadow('card'),
        { backgroundColor: colors.surface, borderRadius: radius.lg, padding: spacing.lg, gap: spacing.md, opacity: pressed ? 0.85 : 1, transform: [{ scale: pressed ? 0.99 : 1 }] },
      ]}>
      <View style={[styles.header, { gap: spacing.md }]}>
        <View style={[styles.icon, { backgroundColor: colors.primarySoft, borderRadius: radius.md }]}>
          <Icon name="bus" size={20} color={colors.primary} />
        </View>
        <View style={styles.flex}>
          <Text style={[typography.heading, { color: colors.text }]} numberOfLines={1}>
            {stop.name}
          </Text>
          {!!stop.toward && (
            <Text style={[typography.caption, { color: colors.text, marginTop: 2 }]} numberOfLines={1}>
              {t('stops.toward', { place: stop.toward })}
            </Text>
          )}
          <View style={[styles.meta, { gap: spacing.xs, marginTop: 2 }]}>
            <Icon name="walk" size={13} color={colors.textMuted} />
            <Text style={[typography.caption, { color: colors.textMuted }]}>
              {t('stops.walk', { count: walkMinutes(stop.distanceM) })} · {formatDistance(stop.distanceM, t)}
            </Text>
          </View>
        </View>
        <Icon name="chevron" size={18} color={colors.textMuted} />
      </View>
      {stop.routes.length > 0 && (
        <View style={[styles.routes, { gap: spacing.xs }]}>
          {stop.routes.map((r) => (
            <RouteBadge key={r.id} shortName={r.shortName} color={r.color} size="sm" />
          ))}
        </View>
      )}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  card: {},
  header: { flexDirection: 'row', alignItems: 'center' },
  icon: { width: 40, height: 40, alignItems: 'center', justifyContent: 'center' },
  flex: { flex: 1 },
  meta: { flexDirection: 'row', alignItems: 'center' },
  routes: { flexDirection: 'row', flexWrap: 'wrap' },
});
