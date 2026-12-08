import { router } from 'expo-router';
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { useTranslation } from 'react-i18next';
import { Keyboard, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { NearbyStop, RouteInfo, Vehicle } from '@/api/types';
import { ArrivalRow } from '@/components/ArrivalRow';
import { Icon } from '@/components/Icon';
import { LiveDot } from '@/components/LiveDot';
import { RouteBadge } from '@/components/RouteBadge';
import { MapFab } from '@/components/map/MapFab';
import { MapSheet, type SheetSnap } from '@/components/map/MapSheet';
import { IS_EXPO_GO, TransitMap } from '@/components/map/TransitMap';
import type { MapMode, MapRegion, TransitMapHandle } from '@/components/map/types';
import { LinePanel } from '@/components/sheet/LinePanel';
import { LineChips, LineResultRow, SectionTitle, StopResultRow } from '@/components/sheet/ResultRows';
import { SearchField } from '@/components/sheet/SearchField';
import { useAllStops, useArrivals, useNearbyStops, useRoutePatterns, useRoutes, useShape, useVehicles } from '@/hooks/data';
import { useAnimatedVehicles } from '@/hooks/useAnimatedVehicles';
import { CITY_CENTER, useUserLocation } from '@/hooks/useUserLocation';
import { useTheme } from '@/theme';
import { formatVehicleStatus } from '@/utils/format';
import { search } from '@/utils/search';
import { tap } from '@/utils/haptics';

/** Stațiile apar doar când harta e suficient de apropiată (altfel ar fi sute de puncte). */
const STOPS_MAX_DELTA = 0.025;

/** Ce e deschis peste hartă: un autobuz sau o stație (peste linia selectată, dacă există). */
type Focus = { kind: 'vehicle'; id: string } | { kind: 'stop'; stop: NearbyStop } | null;

export default function MapScreen() {
  const { t, i18n } = useTranslation();
  const { colors, spacing, radius, typography, shadow, dark } = useTheme();
  const insets = useSafeAreaInsets();
  const mapRef = useRef<TransitMapHandle>(null);

  const location = useUserLocation();
  const vehicles = useVehicles();
  const allStops = useAllStops();
  const routes = useRoutes();
  const [region, setRegion] = useState<MapRegion>({ ...CITY_CENTER, latitudeDelta: 0.06 });
  const [focus, setFocus] = useState<Focus>(null);
  const [line, setLine] = useState<{ route: RouteInfo; dir: number } | null>(null);
  const [query, setQuery] = useState('');
  const [searching, setSearching] = useState(false);
  const [snap, setSnap] = useState<SheetSnap>('peek');
  const [mode, setMode] = useState<MapMode>('2d');

  const showStops = region.latitudeDelta < STOPS_MAX_DELTA;
  const stopsInView = useNearbyStops(showStops && !line ? region : null, 1200);
  const nearby = useNearbyStops(location.coords ?? CITY_CENTER, 700);
  const patterns = useRoutePatterns(line?.route.id);

  const list = useMemo(() => vehicles.data?.vehicles ?? [], [vehicles.data]);
  const lineVehicles = useMemo(() => (line ? list.filter((v) => v.routeId === line.route.id) : list), [list, line]);
  // Autobuzele „alunecă” între actualizări (mai puține cadre pe harta de rezervă din Expo Go)
  const animated = useAnimatedVehicles(lineVehicles, IS_EXPO_GO ? 4 : 15);

  const selectedVehicle = focus?.kind === 'vehicle' ? list.find((v) => v.id === focus.id) : undefined;
  const selectedStop = focus?.kind === 'stop' ? focus.stop : undefined;
  const vehicleShape = useShape(selectedVehicle?.shapeId);
  const pattern = patterns?.filter((p) => p.isMain).find((p) => p.directionId === line?.dir) ?? patterns?.find((p) => p.isMain);
  const stopArrivals = useArrivals(selectedStop?.id);

  // Stațiile de pe hartă: ale liniei (sensul ales) sau cele din zona vizibilă
  const stopsById = useMemo(() => new Map((allStops.data ?? []).map((s) => [s.id, s])), [allStops.data]);
  const mapStops = line
    ? (pattern?.stops ?? []).map((s) => (s.platformId ? stopsById.get(s.platformId) : undefined)).filter((s): s is NearbyStop => !!s)
    : showStops ? (stopsInView.data ?? []) : [];

  const results = useMemo(() => search(query, routes.data ?? [], allStops.data ?? []), [query, routes.data, allStops.data]);

  // ---------- acțiuni ----------
  const flyToStop = (s: NearbyStop) => mapRef.current?.flyTo(s.lat, s.lon, 16.5);
  const openStopFocus = (s: NearbyStop) => {
    Keyboard.dismiss();
    setSearching(false);
    setFocus({ kind: 'stop', stop: s });
    setSnap('half');
    flyToStop(s);
  };
  const openLine = (route: RouteInfo, dir = 0) => {
    Keyboard.dismiss();
    setSearching(false);
    setQuery('');
    setFocus(null);
    setLine({ route, dir });
    setSnap('half');
  };
  const back = () => {
    tap();
    if (focus) return setFocus(null);
    if (searching || query) {
      setQuery('');
      setSearching(false);
      Keyboard.dismiss();
      return;
    }
    if (line) setLine(null);
    setSnap('peek');
  };
  // încadrăm linia când se deschide sau se schimbă sensul (centrul traseului, zoom după întindere; loc pentru panou)
  const fitShapeId = line ? pattern?.shapeId : undefined;
  useEffect(() => {
    if (!fitShapeId || !pattern) return;
    const lats = pattern.shape.coordinates.map((c) => c.latitude), lons = pattern.shape.coordinates.map((c) => c.longitude);
    const span = Math.max(Math.max(...lats) - Math.min(...lats), (Math.max(...lons) - Math.min(...lons)) * 0.7);
    const zoom = Math.min(15, Math.max(11, Math.log2(0.55 / Math.max(span, 0.002)) + 9));
    mapRef.current?.flyTo((Math.min(...lats) + Math.max(...lats)) / 2 - span * 0.25, (Math.min(...lons) + Math.max(...lons)) / 2, zoom);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fitShapeId]);

  const onVehiclePress = useCallback((v: Vehicle) => {
    setFocus({ kind: 'vehicle', id: v.id });
    setSnap((s) => (s === 'peek' ? 'half' : s));
  }, []);
  const onStopPress = useCallback((s: NearbyStop) => {
    setFocus({ kind: 'stop', stop: s });
    setSnap((x) => (x === 'peek' ? 'half' : x));
  }, []);
  const onMapPress = useCallback(() => {
    Keyboard.dismiss();
    setFocus(null);
  }, []);
  const locateMe = () => {
    const c = location.coords ?? CITY_CENTER;
    mapRef.current?.flyTo(c.latitude, c.longitude, 15.5);
  };
  const openStopScreen = (s: NearbyStop) => router.push({ pathname: '/stop/[id]', params: { id: s.id, name: s.name } });

  const shape = selectedVehicle ? vehicleShape : line ? pattern?.shape : undefined;
  const shapeColor = selectedVehicle?.routeColor ?? line?.route.color ?? colors.routeFallback;
  const busesOnDir = line ? lineVehicles.filter((v) => (v.directionId ?? null) === (pattern?.directionId ?? line.dir)) : [];

  // ---------- conținutul panoului ----------
  let body: ReactNode;
  if (selectedVehicle) {
    const r = routes.data?.find((x) => x.id === selectedVehicle.routeId);
    body = (
      <View style={{ padding: spacing.lg, gap: spacing.md }}>
        <View style={[styles.row, { gap: spacing.md }]}>
          <RouteBadge shortName={selectedVehicle.routeShortName ?? '–'} color={selectedVehicle.routeColor} textColor={selectedVehicle.routeTextColor} size="lg" />
          <View style={styles.flex}>
            <Text style={[typography.heading, { color: colors.text }]} numberOfLines={1}>
              {(selectedVehicle.departsAt ? selectedVehicle.departsHeadsign : selectedVehicle.headsign)
                ? t('map.towards', { headsign: selectedVehicle.departsAt ? selectedVehicle.departsHeadsign : selectedVehicle.headsign })
                : selectedVehicle.id}
            </Text>
            <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]}>{`${formatVehicleStatus(selectedVehicle, t, i18n.language)} · ${selectedVehicle.id}`}</Text>
          </View>
        </View>
        {r && line?.route.id !== r.id && (
          <PrimaryButton label={t('line.title', { name: r.shortName })} onPress={() => openLine(r, selectedVehicle.directionId ?? 0)} />
        )}
      </View>
    );
  } else if (selectedStop) {
    const arrivals = stopArrivals.data?.arrivals;
    body = (
      <View>
        <View style={[styles.row, { paddingHorizontal: spacing.lg, paddingTop: spacing.md, gap: spacing.md }]}>
          <View style={styles.flex}>
            <Text style={[typography.heading, { color: colors.text }]} numberOfLines={1}>{selectedStop.name}</Text>
            {!!selectedStop.toward && (
              <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]} numberOfLines={1}>{t('stops.toward', { place: selectedStop.toward })}</Text>
            )}
          </View>
        </View>
        {arrivals === undefined ? (
          <Text style={[typography.caption, styles.note, { color: colors.textMuted }]}>{t('common.loading', { defaultValue: 'Se încarcă…' })}</Text>
        ) : arrivals.length === 0 ? (
          <Text style={[typography.body, styles.note, { color: colors.textMuted }]}>{t('stop.empty')}</Text>
        ) : (
          arrivals.slice(0, 8).map((a) => {
            // sosire live: apăsarea duce la autobuz pe hartă
            const bus = a.vehicleId ? list.find((v) => v.id === a.vehicleId) : undefined;
            return (
              <ArrivalRow
                key={`${a.tripId}-${a.source}`}
                arrival={a}
                onPress={bus ? () => { setFocus({ kind: 'vehicle', id: bus.id }); mapRef.current?.flyTo(bus.lat, bus.lon, 16.5); } : undefined}
              />
            );
          })
        )}
        <View style={{ padding: spacing.lg }}>
          <PrimaryButton label={t('map.allArrivals')} onPress={() => openStopScreen(selectedStop)} />
        </View>
      </View>
    );
  } else if (searching || query) {
    const empty = !!query && !results.routes.length && !results.stops.length;
    body = (
      <View>
        {!allStops.data && !!query && <Text style={[typography.caption, styles.note, { color: colors.textMuted }]}>{t('search.loading')}</Text>}
        {results.routes.length > 0 && <SectionTitle>{t('search.lines')}</SectionTitle>}
        {results.routes.map((r) => <LineResultRow key={r.id} route={r} onPress={() => openLine(r)} />)}
        {results.stops.length > 0 && <SectionTitle>{t('search.stops')}</SectionTitle>}
        {results.stops.map((s) => <StopResultRow key={s.id} stop={s} onPress={() => openStopFocus(s)} />)}
        {empty && allStops.data && <Text style={[typography.body, styles.note, { color: colors.textMuted }]}>{t('search.noResults', { query })}</Text>}
        {!query && routes.data && (
          <>
            <SectionTitle>{t('sheet.allLines')}</SectionTitle>
            <LineChips routes={routes.data} onPress={(r) => openLine(r)} />
          </>
        )}
      </View>
    );
  } else if (line) {
    body = (
      <LinePanel
        route={line.route}
        patterns={patterns}
        direction={pattern?.directionId ?? line.dir}
        onDirection={(d) => setLine({ ...line, dir: d })}
        vehicles={busesOnDir}
        onStopPress={(id) => {
          const s = stopsById.get(id);
          if (s) openStopFocus(s);
        }}
        onVehiclePress={onVehiclePress}
        onClose={() => {
          setLine(null);
          setSnap('peek');
        }}
      />
    );
  } else {
    body = (
      <View>
        <SectionTitle>{t('sheet.nearby')}</SectionTitle>
        {(nearby.data ?? []).slice(0, 6).map((s) => <StopResultRow key={s.id} stop={s} showDistance onPress={() => openStopFocus(s)} />)}
        {routes.data && (
          <>
            <SectionTitle>{t('sheet.allLines')}</SectionTitle>
            <LineChips routes={routes.data} onPress={(r) => openLine(r)} />
          </>
        )}
      </View>
    );
  }

  return (
    <View style={[styles.flex, { backgroundColor: colors.background }]}>
      <TransitMap
        ref={mapRef}
        vehicles={animated}
        stops={mapStops}
        shape={shape}
        shapeColor={shapeColor}
        selectedVehicleId={selectedVehicle?.id}
        selectedStopId={selectedStop?.id}
        focusRouteId={selectedVehicle?.routeId ?? line?.route.id ?? undefined}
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
            {vehicles.error ? t('common.errorGeneric') : t('map.liveBuses', { count: lineVehicles.length })}
          </Text>
        </View>
      </View>

      {/* Dreapta: 2D/3D și locația mea */}
      <View style={[styles.fabs, { top: insets.top + 64, right: spacing.lg }]}>
        <MapFab text={mode === '3d' ? '2D' : '3D'} label={t(mode === '3d' ? 'map.view2d' : 'map.view3d')} active={mode === '3d'}
          onPress={() => setMode((m) => (m === '3d' ? '2d' : '3d'))} />
        <MapFab icon="locate" label={t('map.locateMe')} onPress={locateMe} />
      </View>

      <MapSheet
        snap={snap}
        onSnapChange={(s) => {
          if (s !== 'full') Keyboard.dismiss();
          setSnap(s);
        }}
        header={
          <SearchField
            value={query}
            onChange={(v) => {
              setQuery(v);
              setFocus(null);
            }}
            onFocus={() => {
              setSearching(true);
              setFocus(null);
              setSnap('full');
            }}
            onBack={focus || line || searching || query ? back : undefined}
          />
        }>
        <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={{ paddingBottom: spacing.xl }}>
          {body}
        </ScrollView>
      </MapSheet>
    </View>
  );
}

function PrimaryButton({ label, onPress }: { label: string; onPress: () => void }) {
  const { colors, radius, spacing, typography } = useTheme();
  return (
    <Pressable
      onPress={() => {
        tap();
        onPress();
      }}
      style={({ pressed }) => [styles.button, { backgroundColor: colors.primary, borderRadius: radius.md, paddingVertical: spacing.md, opacity: pressed ? 0.85 : 1 }]}>
      <Text style={[typography.bodyStrong, { color: colors.primaryText }]}>{label}</Text>
      <Icon name="chevron" size={16} color={colors.primaryText} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  flex: { flex: 1 },
  row: { flexDirection: 'row', alignItems: 'center' },
  topBar: { position: 'absolute', left: 0, right: 0, flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center' },
  pill: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 12, paddingVertical: 8 },
  logo: { width: 22, height: 22, borderRadius: 11, alignItems: 'center', justifyContent: 'center' },
  fabs: { position: 'absolute', gap: 10 },
  note: { paddingHorizontal: 16, paddingVertical: 12 },
  button: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 4 },
});
