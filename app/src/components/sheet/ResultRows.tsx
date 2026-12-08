import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import type { NearbyStop, RouteInfo } from '@/api/types';
import { useTheme } from '@/theme';
import { formatDistance, walkMinutes } from '@/utils/format';
import { tap } from '@/utils/haptics';
import { Icon } from '../Icon';
import { RouteBadge } from '../RouteBadge';

/** O stație (pe un sens de mers) în rezultatele căutării / „în apropiere”. */
export function StopResultRow({ stop, onPress, showDistance }: { stop: NearbyStop; onPress: () => void; showDistance?: boolean }) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  return (
    <Pressable
      onPress={() => {
        tap();
        onPress();
      }}
      style={({ pressed }) => [styles.row, { paddingHorizontal: spacing.lg, paddingVertical: spacing.md, gap: spacing.md, opacity: pressed ? 0.7 : 1 }]}>
      <View style={[styles.icon, { backgroundColor: colors.primarySoft, borderRadius: radius.md }]}>
        <Icon name="stops" size={18} color={colors.primary} />
      </View>
      <View style={styles.flex}>
        <Text style={[typography.bodyStrong, { color: colors.text }]} numberOfLines={1}>
          {stop.name}
        </Text>
        <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]} numberOfLines={1}>
          {[
            stop.toward ? t('stops.toward', { place: stop.toward }) : null,
            showDistance ? `${t('stops.walk', { count: walkMinutes(stop.distanceM) })} · ${formatDistance(stop.distanceM, t)}` : null,
          ]
            .filter(Boolean)
            .join(' · ')}
        </Text>
        {stop.routes.length > 0 && (
          <View style={[styles.badges, { gap: spacing.xs, marginTop: spacing.xs }]}>
            {stop.routes.slice(0, 8).map((r) => (
              <RouteBadge key={r.id} shortName={r.shortName} color={r.color} size="sm" />
            ))}
          </View>
        )}
      </View>
      <Icon name="chevron" size={16} color={colors.textMuted} />
    </Pressable>
  );
}

/** O linie în rezultate: numărul în culoarea liniei + capetele traseului. */
export function LineResultRow({ route, onPress }: { route: RouteInfo; onPress: () => void }) {
  const { colors, spacing, typography } = useTheme();
  return (
    <Pressable
      onPress={() => {
        tap();
        onPress();
      }}
      style={({ pressed }) => [styles.row, { paddingHorizontal: spacing.lg, paddingVertical: spacing.md, gap: spacing.md, opacity: pressed ? 0.7 : 1 }]}>
      <RouteBadge shortName={route.shortName} color={route.color} textColor={route.textColor} size="md" />
      <Text style={[typography.body, styles.flex, { color: colors.text }]} numberOfLines={1}>
        {route.longName ?? ''}
      </Text>
      <Icon name="chevron" size={16} color={colors.textMuted} />
    </Pressable>
  );
}

/** Toate liniile, ca „pastile” care se pot apăsa (vizibile când nu se caută nimic). */
export function LineChips({ routes, onPress }: { routes: RouteInfo[]; onPress: (r: RouteInfo) => void }) {
  const { spacing } = useTheme();
  return (
    <View style={[styles.chips, { gap: spacing.sm, paddingHorizontal: spacing.lg }]}>
      {routes.map((r) => (
        <Pressable
          key={r.id}
          onPress={() => {
            tap();
            onPress(r);
          }}
          accessibilityRole="button"
          accessibilityLabel={r.shortName}
          style={({ pressed }) => ({ opacity: pressed ? 0.7 : 1 })}>
          <RouteBadge shortName={r.shortName} color={r.color} textColor={r.textColor} size="md" />
        </Pressable>
      ))}
    </View>
  );
}

export function SectionTitle({ children }: { children: string }) {
  const { colors, spacing, typography } = useTheme();
  return <Text style={[typography.overline, { color: colors.textMuted, paddingHorizontal: spacing.lg, paddingTop: spacing.lg, paddingBottom: spacing.xs }]}>{children}</Text>;
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center' },
  flex: { flex: 1 },
  icon: { width: 36, height: 36, alignItems: 'center', justifyContent: 'center' },
  badges: { flexDirection: 'row', flexWrap: 'wrap' },
  chips: { flexDirection: 'row', flexWrap: 'wrap' },
});
