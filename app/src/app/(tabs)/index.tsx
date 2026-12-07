import { router } from 'expo-router';
import { useCallback, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { StyleSheet, Text, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { NearbyStop, Vehicle } from '@/api/types';
import { Icon } from '@/components/Icon';
import { LiveDot } from '@/components/LiveDot';
import { RouteBadge } from '@/components/RouteBadge';
import { ArrivalChips } from '@/components/map/ArrivalChips';
import { BottomCard } from '@/components/map/BottomCard';
import { MapFab } from '@/components/map/MapFab';
import { IS_EXPO_GO, TransitMap } from '@/components/map/TransitMap';
import type { MapMode, MapRegion, TransitMapHandle } from '@/components/map/types';
import { useArrivals, useNearbyStops, useShape, useVehicles } from '@/hooks/data';
import { useAnimatedVehicles } from '@/hooks/useAnimatedVehicles';
import { CITY_CENTER, useUserLocation } from '@/hooks/useUserLocation';
import { useTheme } from '@/theme';
import { formatDelay, formatDistance, walkMinutes } from '@/utils/format';

/** Stațiile apar doar când harta e suficient de apropiată (altfel ar fi sute de puncte). */
const STOPS_MAX_DELTA = 0.025;

type Selection = { kind: 'vehicle'; id: string } | { kind: 'stop'; stop: NearbyStop } | null;

export default function MapScreen() {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography, shadow, dark } = useTheme();
  const insets = useSafeAreaInsets();
  const mapRef = useRef<TransitMapHandle>(null);

  const location = useUserLocation();
  const vehicles = useVehicles();
  const [region, setRegion] = useState<MapRegion>({ ...CITY_CENTER, latitudeDelta: 0.06 });
  const [selection, setSelection] = useState<Selection>(null);
  const [mode, setMode] = useState<MapMode>('2d');

  const showStops = region.latitudeDelta < STOPS_MAX_DELTA;
  const stops = useNearbyStops(showStops ? region : null, 1200);
  const nearby = useNearbyStops(location.coords, 600);
  const nearest = nearby.data?.[0];

  const list = useMemo(() => vehicles.data?.vehicles ?? [], [vehicles.data]);
  // Autobuzele „alunecă” între actualizări (mai puține cadre pe harta de rezervă din Expo Go)
  const animated = useAnimatedVehicles(list, IS_EXPO_GO ? 4 : 15);
  const selectedVehicle = selection?.kind === 'vehicle' ? list.find((v) => v.id === selection.id) : undefined;
  const selectedStop = selection?.kind === 'stop' ? selection.stop : undefined;
  const shape = useShape(selectedVehicle?.shapeId);

  // Sosirile pentru cardul de jos: stația selectată sau, implicit, cea mai apropiată.
  const cardStop = selectedStop ?? (!selection ? nearest : undefined);
  const cardArrivals = useArrivals(cardStop?.id);

  const onVehiclePress = useCallback((v: Vehicle) => setSelection({ kind: 'vehicle', id: v.id }), []);
  const onStopPress = useCallback((s: NearbyStop) => setSelection({ kind: 'stop', stop: s }), []);
  const onMapPress = useCallback(() => setSelection(null), []);

  const locateMe = () => {
    const c = location.coords ?? CITY_CENTER;
    mapRef.current?.flyTo(c.latitude, c.longitude, 15.5);
  };
  const openStop = (s: NearbyStop) => router.push({ pathname: '/stop/[id]', params: { id: s.id, name: s.name } });

  return (
    <View style={[styles.flex, { backgroundColor: colors.background }]}>
      <TransitMap
        ref={mapRef}
        vehicles={animated}
        stops={showStops ? (stops.data ?? []) : []}
        shape={shape}
        shapeColor={selectedVehicle?.routeColor ?? colors.routeFallback}
        selectedVehicleId={selectedVehicle?.id}
        selectedStopId={selectedStop?.id}
        focusRouteId={selectedVehicle?.routeId ?? undefined}
        showUserLocation={location.status === 'granted'}
        mode={mode}
        dark={dark}
        initialCenter={CITY_CENTER}
        onVehiclePress={onVehiclePress}
        onStopPress={onStopPress}
        onMapPress={onMapPress}
        onRegionChange={setRegion}
      />

      {/* Sus: titlu + numărul de autobuze live */}
      <View style={[styles.topBar, { top: insets.top + spacing.sm, paddingHorizontal: spacing.lg }]} pointerEvents="box-none">
        <View style={[styles.pill, shadow('floating'), { backgroundColor: colors.surfaceGlass, borderRadius: radius.pill, gap: spacing.sm }]}>
          <View style={[styles.logo, { backgroundColor: colors.primary }]}>
            <Icon name="bus" size={14} color={colors.primaryText} />
          </View>
          <Text style={[typography.bodyStrong, { color: colors.text }]}>{t('map.title')}</Text>
        </View>
        <View style={[styles.pill, shadow('floating'), { backgroundColor: colors.surfaceGlass, borderRadius: radius.pill, gap: spacing.sm }]}>
          {vehicles.error ? <Icon name="wifiOff" size={14} color={colors.danger} /> : <LiveDot color={colors.live} />}
          <Text style={[typography.caption, { color: colors.text }]}>
            {vehicles.error ? t('common.errorGeneric') : t('map.liveBuses', { count: list.length })}
          </Text>
        </View>
      </View>

      {/* Dreapta: 2D/3D și locația mea */}
      <View style={[styles.fabs, { top: insets.top + 64, right: spacing.lg }]}>
        <MapFab
          text={mode === '3d' ? '2D' : '3D'}
          label={t(mode === '3d' ? 'map.view2d' : 'map.view3d')}
          active={mode === '3d'}
          onPress={() => setMode((m) => (m === '3d' ? '2d' : '3d'))}
        />
        <MapFab icon="locate" label={t('map.locateMe')} onPress={locateMe} />
      </View>

      {/* Jos: carduri (lăsăm loc pentru atribuirea hărții în colțul stânga-jos) */}
      <View style={[styles.bottom, { paddingHorizontal: spacing.md, paddingBottom: spacing.xl + spacing.xs }]} pointerEvents="box-none">
        {selectedVehicle ? (
          <BottomCard
            leading={
              <RouteBadge
                shortName={selectedVehicle.routeShortName ?? '?'}
                color={selectedVehicle.routeColor}
                textColor={selectedVehicle.routeTextColor}
                size="lg"
              />
            }
            title={selectedVehicle.headsign ? t('map.towards', { headsign: selectedVehicle.headsign }) : selectedVehicle.id}
            subtitle={`${formatDelay(selectedVehicle.delayMin, t)} · ${selectedVehicle.id}`}
            onClose={() => setSelection(null)}
          />
        ) : cardStop ? (
          <BottomCard
            overline={selectedStop ? undefined : t('map.nearestStop')}
            title={cardStop.name}
            subtitle={`${t('stops.walk', { count: walkMinutes(cardStop.distanceM) })} · ${formatDistance(cardStop.distanceM, t)}`}
            actionLabel={t('map.allArrivals')}
            onAction={() => openStop(cardStop)}
            onClose={selectedStop ? () => setSelection(null) : undefined}>
            <ArrivalChips arrivals={cardArrivals.data?.arrivals} />
          </BottomCard>
        ) : !showStops ? (
          <View style={styles.hintWrap}>
            <Text style={[typography.caption, styles.hint, shadow('card'), { color: colors.textMuted, backgroundColor: colors.surfaceGlass }]}>
              {t('map.zoomInForStops')}
            </Text>
          </View>
        ) : null}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  flex: { flex: 1 },
  topBar: { position: 'absolute', left: 0, right: 0, flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center' },
  pill: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 12, paddingVertical: 8 },
  logo: { width: 22, height: 22, borderRadius: 11, alignItems: 'center', justifyContent: 'center' },
  fabs: { position: 'absolute', gap: 10 },
  bottom: { position: 'absolute', left: 0, right: 0, bottom: 0 },
  hintWrap: { alignItems: 'center' },
  hint: { paddingHorizontal: 12, paddingVertical: 6, borderRadius: 999, overflow: 'hidden' },
});
