import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import type { RouteInfo, RoutePattern, Vehicle } from '@/api/types';
import { useTheme } from '@/theme';
import { tap } from '@/utils/haptics';
import { Icon } from '../Icon';
import { RouteBadge } from '../RouteBadge';

interface Props {
  route: RouteInfo;
  patterns: RoutePattern[] | undefined;
  direction: number;
  onDirection: (d: number) => void;
  /** Autobuzele liniei pe sensul ales, cu următoarea stație (pentru 🚌 în dreptul stației). */
  vehicles: Vehicle[];
  onStopPress: (platformId: string) => void;
  onVehiclePress: (v: Vehicle) => void;
  onClose: () => void;
}

/** Linia selectată: Tur / Retur + stațiile în ordine, cu autobuzele înaintea stației spre care merg. */
export function LinePanel({ route, patterns, direction, onDirection, vehicles, onStopPress, onVehiclePress, onClose }: Props) {
  const { t, i18n } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  const mains = (patterns ?? []).filter((p) => p.isMain);
  const pat = mains.find((p) => p.directionId === direction) ?? mains[0];
  const lc = route.color ?? colors.routeFallback;

  const byStop = new Map<string, Vehicle[]>();
  for (const v of vehicles) if (v.nextStopId) (byStop.get(v.nextStopId) ?? byStop.set(v.nextStopId, []).get(v.nextStopId)!).push(v);

  return (
    <View>
      <View style={[styles.row, { paddingHorizontal: spacing.lg, paddingTop: spacing.md, gap: spacing.md }]}>
        <RouteBadge shortName={route.shortName} color={route.color} textColor={route.textColor} size="lg" />
        <View style={styles.flex}>
          <Text style={[typography.heading, { color: colors.text }]}>{t('line.title', { name: route.shortName })}</Text>
          <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]} numberOfLines={1}>
            {pat ? `${pat.fromName} → ${pat.toName}` : patterns ? t('line.unavailable') : t('line.loading')}
          </Text>
        </View>
        <Pressable onPress={onClose} hitSlop={12} accessibilityRole="button" accessibilityLabel={t('common.close')}
          style={[styles.close, { backgroundColor: colors.surfaceMuted }]}>
          <Icon name="close" size={16} color={colors.textMuted} />
        </Pressable>
      </View>

      {mains.length > 1 && (
        <View style={[styles.seg, { backgroundColor: colors.surfaceMuted, borderRadius: radius.md, marginHorizontal: spacing.lg, marginTop: spacing.md }]}>
          {mains.map((p) => {
            const on = p.directionId === pat?.directionId;
            return (
              <Pressable
                key={p.directionId}
                onPress={() => {
                  tap();
                  onDirection(p.directionId);
                }}
                accessibilityRole="tab"
                accessibilityState={{ selected: on }}
                style={[styles.segBtn, { borderRadius: radius.sm + 2, backgroundColor: on ? colors.surface : 'transparent' }]}>
                <Text style={[typography.bodyStrong, { color: on ? colors.text : colors.textMuted, fontSize: 13 }]}>
                  {t(p.directionId === 0 ? 'line.outbound' : 'line.inbound')}
                </Text>
                <Text style={[typography.caption, { color: colors.textMuted }]} numberOfLines={1}>
                  {t('stops.toward', { place: p.toName })}
                </Text>
              </Pressable>
            );
          })}
        </View>
      )}

      {pat && (
        <Text style={[typography.caption, { color: colors.textMuted, paddingHorizontal: spacing.lg, paddingTop: spacing.md }]}>
          {t('line.meta', { stops: pat.stops.length, km: (pat.lengthM / 1000).toLocaleString(i18n.language, { maximumFractionDigits: 1, minimumFractionDigits: 1 }) })} · {t('line.busesOnDir', { count: vehicles.length })}
        </Text>
      )}

      <View style={{ paddingHorizontal: spacing.lg, paddingTop: spacing.sm }}>
        {(pat?.stops ?? []).map((s, i, all) => {
          const end = i === 0 || i === all.length - 1;
          const here = byStop.get(s.stopId) ?? [];
          return (
            <Pressable
              key={`${s.seq}-${s.stopId}`}
              disabled={!s.platformId}
              onPress={() => s.platformId && onStopPress(s.platformId)}
              style={({ pressed }) => [styles.tl, { opacity: pressed ? 0.6 : 1 }]}>
              <View style={styles.rail}>
                <View style={[styles.railLine, { backgroundColor: lc, top: i === 0 ? '50%' : 0, bottom: i === all.length - 1 ? '50%' : 0 }]} />
                <View style={[styles.dot, end && styles.dotEnd, { borderColor: lc, backgroundColor: colors.surface }]} />
              </View>
              <Text style={[end ? typography.bodyStrong : typography.body, styles.flex, { color: colors.text }]} numberOfLines={1}>
                {s.name}
              </Text>
              {here.map((v) => (
                <Pressable key={v.id} onPress={() => onVehiclePress(v)} hitSlop={6}
                  style={[styles.bus, { backgroundColor: lc, borderRadius: radius.pill }]}>
                  <Icon name="bus" size={12} color={route.textColor ?? '#fff'} />
                  {(v.delayMin ?? 0) >= 2 && <Text style={[typography.caption, { color: route.textColor ?? '#fff' }]}>+{v.delayMin}</Text>}
                </Pressable>
              ))}
            </Pressable>
          );
        })}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center' },
  flex: { flex: 1 },
  close: { width: 28, height: 28, borderRadius: 14, alignItems: 'center', justifyContent: 'center' },
  seg: { flexDirection: 'row', padding: 3, gap: 3 },
  segBtn: { flex: 1, paddingVertical: 7, paddingHorizontal: 10 },
  tl: { flexDirection: 'row', alignItems: 'center', minHeight: 40, gap: 10 },
  rail: { width: 18, alignSelf: 'stretch', alignItems: 'center', justifyContent: 'center' },
  railLine: { position: 'absolute', width: 4, left: 7 },
  dot: { width: 12, height: 12, borderRadius: 6, borderWidth: 3 },
  dotEnd: { width: 16, height: 16, borderRadius: 8 },
  bus: { flexDirection: 'row', alignItems: 'center', gap: 3, paddingHorizontal: 7, paddingVertical: 3 },
});
