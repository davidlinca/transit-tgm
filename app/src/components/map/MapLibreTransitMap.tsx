import { Camera, type CameraRef, GeoJSONSource, Layer, Map, UserLocation } from '@maplibre/maplibre-react-native';
import { useEffect, useImperativeHandle, useMemo, useRef, type Ref } from 'react';
import { StyleSheet } from 'react-native';
import { useTheme } from '@/theme';
import { DARK_BUILDINGS_COLOR, MAP_CAMERA, MAP_STYLE_URL } from '@/theme/map';
import { BUS_LEVELS, busFootprint, WINDOW_COLOR } from '@/utils/busModel';
import { tap } from '@/utils/haptics';
import type { TransitMapHandle, TransitMapProps } from './types';

/** De la acest zoom, autobuzele apar ca machete 3D; mai departe, ca cercuri cu numărul liniei. */
const MODEL_MIN_ZOOM = 15;

/**
 * Harta principală: MapLibre + OpenFreeMap (vector tiles OpenMapTiles, date OpenStreetMap).
 * Autobuzele sunt straturi native (rapide, la 15 cadre/s): cerc + etichetă departe, machetă 3D aproape.
 * Necesită development build (nu rulează în Expo Go).
 */
export default function MapLibreTransitMap(props: TransitMapProps & { ref?: Ref<TransitMapHandle> }) {
  const { vehicles, stops, shape, shapeColor, selectedVehicleId, selectedStopId, focusRouteId, showUserLocation, mode, dark, initialCenter } = props;
  const { colors } = useTheme();
  const camera = useRef<CameraRef>(null);
  const center = useRef<[number, number]>([initialCenter.longitude, initialCenter.latitude]);
  const zoom = useRef(MAP_CAMERA.initialZoom);
  /** O atingere pe un autobuz/stație declanșează și onPress-ul hărții; îl ignorăm imediat după. */
  const featurePressAt = useRef(0);
  const labelFont = dark ? 'Noto Sans Regular' : 'Noto Sans Bold';

  useImperativeHandle(props.ref, () => ({
    flyTo: (latitude, longitude, z = 15) => {
      camera.current?.flyTo({ center: [longitude, latitude], zoom: mode === '3d' ? Math.max(z, MAP_CAMERA.zoom3d) : z, duration: 700 });
    },
  }));

  useEffect(() => {
    camera.current?.easeTo({
      center: center.current,
      pitch: mode === '3d' ? MAP_CAMERA.pitch3d : 0,
      zoom: mode === '3d' ? Math.max(zoom.current, MAP_CAMERA.zoom3d) : zoom.current,
      duration: 700,
      easing: 'ease',
    });
  }, [mode]);

  const vehiclesGeo = useMemo<GeoJSON.FeatureCollection>(
    () => ({
      type: 'FeatureCollection',
      features: vehicles.map((v) => ({
        type: 'Feature',
        geometry: { type: 'Point', coordinates: [v.lon, v.lat] },
        properties: {
          id: v.id,
          label: v.routeShortName ?? '–',
          color: v.routeColor ?? colors.routeFallback,
          textColor: v.routeTextColor ?? '#FFFFFF',
          selected: v.id === selectedVehicleId,
          opacity: focusRouteId && v.routeId !== focusRouteId ? 0.3 : 1,
        },
      })),
    }),
    [vehicles, selectedVehicleId, focusRouteId, colors.routeFallback],
  );

  // Macheta: trei niveluri extrudate (caroserie, geamuri, acoperiș) pe amprenta orientată a autobuzului
  const modelsGeo = useMemo<GeoJSON.FeatureCollection>(
    () => ({
      type: 'FeatureCollection',
      features: zoom.current < MODEL_MIN_ZOOM - 0.5
        ? []
        : vehicles.flatMap((v) => {
            const ring = busFootprint(v.lon, v.lat, v.bearing ?? 0);
            const color = v.routeColor ?? colors.routeFallback;
            return BUS_LEVELS.map((l) => ({
              type: 'Feature' as const,
              geometry: { type: 'Polygon' as const, coordinates: [ring] },
              properties: { id: v.id, color: l.part === 'windows' ? WINDOW_COLOR : color, base: l.base, height: l.height },
            }));
          }),
    }),
    [vehicles, colors.routeFallback],
  );

  const stopsGeo = useMemo<GeoJSON.FeatureCollection>(
    () => ({
      type: 'FeatureCollection',
      features: stops.map((s) => ({
        type: 'Feature',
        geometry: { type: 'Point', coordinates: [s.lon, s.lat] },
        properties: { id: s.id, selected: s.id === selectedStopId },
      })),
    }),
    [stops, selectedStopId],
  );

  const shapeGeo = useMemo<GeoJSON.Feature | null>(
    () =>
      shape
        ? { type: 'Feature', geometry: { type: 'LineString', coordinates: shape.coordinates.map((c) => [c.longitude, c.latitude]) }, properties: {} }
        : null,
    [shape],
  );

  const onVehicleFeature = (id: unknown) => {
    const v = vehicles.find((x) => x.id === id);
    if (!v) return;
    featurePressAt.current = Date.now();
    tap();
    props.onVehiclePress(v);
  };

  return (
    <Map
      style={StyleSheet.absoluteFill}
      mapStyle={dark ? MAP_STYLE_URL.dark : MAP_STYLE_URL.light}
      logo={false}
      compass={false}
      attributionPosition={{ bottom: 6, left: 8 }}
      onPress={() => {
        if (Date.now() - featurePressAt.current > 400) props.onMapPress();
      }}
      onRegionDidChange={(e) => {
        const { center: c, zoom: z, bounds } = e.nativeEvent;
        center.current = c;
        zoom.current = z;
        props.onRegionChange({ latitude: c[1], longitude: c[0], latitudeDelta: Math.abs(bounds[3] - bounds[1]) });
      }}>
      <Camera ref={camera} initialViewState={{ center: center.current, zoom: MAP_CAMERA.initialZoom }} />

      {/* Clădiri 3D pe stilul întunecat (stilul Liberty le are deja) */}
      {dark && mode === '3d' && (
        <Layer
          id="tgm-buildings-3d"
          type="fill-extrusion"
          source="openmaptiles"
          source-layer="building"
          minzoom={14}
          style={{
            fillExtrusionColor: DARK_BUILDINGS_COLOR,
            fillExtrusionHeight: ['get', 'render_height'],
            fillExtrusionBase: ['get', 'render_min_height'],
            fillExtrusionOpacity: 0.85,
          }}
        />
      )}

      {shapeGeo && (
        <GeoJSONSource id="tgm-shape" data={shapeGeo}>
          <Layer id="tgm-shape-casing" type="line" style={{ lineColor: dark ? '#000000' : '#FFFFFF', lineWidth: 9, lineOpacity: 0.8, lineCap: 'round', lineJoin: 'round' }} />
          <Layer id="tgm-shape-line" type="line" style={{ lineColor: shapeColor, lineWidth: 5, lineCap: 'round', lineJoin: 'round' }} />
        </GeoJSONSource>
      )}

      <GeoJSONSource
        id="tgm-stops"
        data={stopsGeo}
        hitbox={{ top: 12, right: 12, bottom: 12, left: 12 }}
        onPress={(e) => {
          const id = e.nativeEvent.features[0]?.properties?.id;
          const stop = stops.find((s) => s.id === id);
          if (!stop) return;
          featurePressAt.current = Date.now();
          tap();
          props.onStopPress(stop);
        }}>
        <Layer
          id="tgm-stops-circle"
          type="circle"
          style={{
            circleRadius: ['case', ['get', 'selected'], 9, 6],
            circleColor: ['case', ['get', 'selected'], colors.primary, colors.surface],
            circleStrokeColor: ['case', ['get', 'selected'], colors.surface, colors.mapStop],
            circleStrokeWidth: ['case', ['get', 'selected'], 4, 3],
            circlePitchAlignment: 'map',
          }}
        />
      </GeoJSONSource>

      {showUserLocation && <UserLocation animated accuracy />}

      <GeoJSONSource id="tgm-bus-models" data={modelsGeo} onPress={(e) => onVehicleFeature(e.nativeEvent.features[0]?.properties?.id)}>
        <Layer
          id="tgm-bus-model"
          type="fill-extrusion"
          minzoom={MODEL_MIN_ZOOM}
          style={{
            fillExtrusionColor: ['get', 'color'],
            fillExtrusionBase: ['get', 'base'],
            fillExtrusionHeight: ['get', 'height'],
            fillExtrusionOpacity: 0.96,
          }}
        />
      </GeoJSONSource>

      <GeoJSONSource
        id="tgm-vehicles"
        data={vehiclesGeo}
        hitbox={{ top: 14, right: 14, bottom: 14, left: 14 }}
        onPress={(e) => onVehicleFeature(e.nativeEvent.features[0]?.properties?.id)}>
        <Layer
          id="tgm-vehicle-halo"
          type="circle"
          filter={['==', ['get', 'selected'], true]}
          style={{ circleRadius: 20, circleColor: ['get', 'color'], circleOpacity: 0.25, circlePitchAlignment: 'map' }}
        />
        <Layer
          id="tgm-vehicle-dot"
          type="circle"
          maxzoom={MODEL_MIN_ZOOM}
          style={{
            circleRadius: ['interpolate', ['linear'], ['zoom'], 11, 8, 15, 13],
            circleColor: ['get', 'color'],
            circleStrokeColor: '#FFFFFF',
            circleStrokeWidth: 2.5,
            circleOpacity: ['get', 'opacity'],
            circleStrokeOpacity: ['get', 'opacity'],
          }}
        />
        <Layer
          id="tgm-vehicle-label"
          type="symbol"
          style={{
            textField: ['get', 'label'],
            textFont: [labelFont],
            textSize: ['interpolate', ['linear'], ['zoom'], 11, 10, 15, 12, 18, 14],
            textAllowOverlap: true,
            textIgnorePlacement: true,
            textOffset: ['step', ['zoom'], ['literal', [0, 0]], MODEL_MIN_ZOOM, ['literal', [0, -2.6]]],
            textColor: ['get', 'textColor'],
            textOpacity: ['get', 'opacity'],
            textHaloColor: ['step', ['zoom'], 'rgba(0,0,0,0)', MODEL_MIN_ZOOM, ['get', 'color']],
            textHaloWidth: 3,
          }}
        />
      </GeoJSONSource>
    </Map>
  );
}
