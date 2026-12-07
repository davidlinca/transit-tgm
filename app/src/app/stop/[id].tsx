import { Stack, useLocalSearchParams } from 'expo-router';
import { useMemo } from 'react';
import { useTranslation } from 'react-i18next';
import { FlatList, RefreshControl, StyleSheet, Text, View } from 'react-native';
import { ArrivalRow } from '@/components/ArrivalRow';
import { LiveDot } from '@/components/LiveDot';
import { RouteBadge } from '@/components/RouteBadge';
import { StateView } from '@/components/StateView';
import { useArrivals } from '@/hooks/data';
import { useTheme } from '@/theme';
import { formatClock } from '@/utils/format';

export default function StopScreen() {
  const { id, name } = useLocalSearchParams<{ id: string; name?: string }>();
  const { t, i18n } = useTranslation();
  const { colors, spacing, radius, typography, shadow } = useTheme();
  const arrivals = useArrivals(id);
  const title = arrivals.data?.stop.name ?? name ?? '';
  const list = arrivals.data?.arrivals ?? [];

  // Liniile care apar în sosiri, fără dubluri (pentru antet)
  const routes = useMemo(() => {
    const m = new Map<string, (typeof list)[number]>();
    for (const a of list) if (!m.has(a.routeId)) m.set(a.routeId, a);
    return [...m.values()].sort((a, b) => a.routeShortName.localeCompare(b.routeShortName, 'ro', { numeric: true }));
  }, [list]);
  const hasLive = list.some((a) => a.source === 'gps');

  return (
    <>
      <Stack.Screen options={{ title: '' }} />
      {arrivals.loading ? (
        <StateView kind="loading" />
      ) : arrivals.error && !arrivals.data ? (
        <StateView kind="error" error={arrivals.error} onRetry={arrivals.refresh} />
      ) : (
        <FlatList
          data={list}
          keyExtractor={(a) => `${a.tripId}-${a.source}`}
          contentContainerStyle={{ paddingBottom: spacing.xxl, flexGrow: 1 }}
          renderItem={({ item, index }) => (
            <View
              style={[
                { backgroundColor: colors.surface, marginHorizontal: spacing.lg },
                index === 0 && { borderTopLeftRadius: radius.lg, borderTopRightRadius: radius.lg },
                index === list.length - 1 && { borderBottomLeftRadius: radius.lg, borderBottomRightRadius: radius.lg },
                index > 0 && { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: colors.border },
              ]}>
              <ArrivalRow arrival={item} />
            </View>
          )}
          ListHeaderComponent={
            <View style={{ paddingHorizontal: spacing.lg, paddingBottom: spacing.lg, gap: spacing.md }}>
              <Text style={[typography.display, { color: colors.text }]}>{title}</Text>
              {!!arrivals.data?.stop.toward && (
                <Text style={[typography.body, { color: colors.textMuted, marginTop: -spacing.sm }]}>
                  {t('stops.toward', { place: arrivals.data.stop.toward })}
                </Text>
              )}
              {routes.length > 0 && (
                <View style={[styles.wrap, { gap: spacing.xs }]}>
                  {routes.map((r) => (
                    <RouteBadge key={r.routeId} shortName={r.routeShortName} color={r.routeColor} textColor={r.routeTextColor} size="sm" />
                  ))}
                </View>
              )}
              <View style={[styles.row, { gap: spacing.sm, marginTop: spacing.sm }]}>
                <Text style={[typography.overline, { color: colors.textMuted, flex: 1 }]}>{t('stop.arrivals')}</Text>
                {hasLive && <LiveDot color={colors.live} size={6} />}
                {arrivals.data && (
                  <Text style={[typography.caption, { color: colors.textMuted }]}>
                    {t('stop.updated', { time: formatClock(arrivals.data.generatedAt, i18n.language) })}
                  </Text>
                )}
              </View>
            </View>
          }
          ListEmptyComponent={
            <View style={[shadow('card'), { marginHorizontal: spacing.lg, backgroundColor: colors.surface, borderRadius: radius.lg }]}>
              <StateView kind="empty" message={t('stop.empty')} />
            </View>
          }
          refreshControl={<RefreshControl refreshing={arrivals.refreshing} onRefresh={arrivals.refresh} tintColor={colors.primary} />}
        />
      )}
    </>
  );
}

const styles = StyleSheet.create({
  wrap: { flexDirection: 'row', flexWrap: 'wrap' },
  row: { flexDirection: 'row', alignItems: 'center' },
});
