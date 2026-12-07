import { useEffect, useImperativeHandle, useMemo, useRef, type Ref } from 'react';
import { Platform, StyleSheet } from 'react-native';
import MapView, { Polyline, type Region } from 'react-native-maps';
import { StopMarker } from './StopMarker';
import type { TransitMapHandle, TransitMapProps } from './types';
import { VehicleMarker } from './VehicleMarker';

/**
 * Harta de rezervă pentru Expo Go: react-native-maps (Apple Maps pe iOS, Google Maps pe Android).
 * Modul 3D înclină camera; pe iOS apar și clădirile 3D ale Apple Maps.
 */
export default function NativeTransitMap(props: TransitMapProps & { ref?: Ref<TransitMapHandle> }) {
  const { vehicles, stops, shape, shapeColor, selectedVehicleId, selectedStopId, focusRouteId, showUserLocation, mode, dark, initialCenter } = props;
  const mapRef = useRef<MapView>(null);
  const region = useRef<Region>({ ...initialCenter, latitudeDelta: 0.06, longitudeDelta: 0.06 });

  useImperativeHandle(props.ref, () => ({
    flyTo: (latitude, longitude, zoom = 15) => {
      mapRef.current?.animateCamera({ center: { latitude, longitude }, zoom, altitude: 40_000_000 / 2 ** zoom, pitch: mode === '3d' ? 60 : 0 }, { duration: 500 });
    },
  }));

  useEffect(() => {
    const r = region.current;
    const zoom = mode === '3d' ? 16.5 : Math.min(15, Math.log2(360 / r.latitudeDelta));
    mapRef.current?.animateCamera(
      { center: { latitude: r.latitude, longitude: r.longitude }, pitch: mode === '3d' ? 60 : 0, zoom, altitude: 40_000_000 / 2 ** zoom },
      { duration: 600 },
    );
  }, [mode]);

  const markers = useMemo(
    () =>
      vehicles.map((v) => (
        <VehicleMarker
          key={v.id}
          vehicle={v}
          selected={v.id === selectedVehicleId}
          dimmed={!!focusRouteId && v.routeId !== focusRouteId}
          onPress={props.onVehiclePress}
        />
      )),
    [vehicles, selectedVehicleId, focusRouteId, props.onVehiclePress],
  );

  return (
    <MapView
      ref={mapRef}
      style={StyleSheet.absoluteFill}
      initialRegion={region.current}
      mapType={Platform.OS === 'ios' ? 'mutedStandard' : 'standard'}
      userInterfaceStyle={dark ? 'dark' : 'light'}
      showsUserLocation={showUserLocation}
      showsMyLocationButton={false}
      showsCompass={false}
      showsPointsOfInterests={false}
      showsBuildings
      toolbarEnabled={false}
      onRegionChangeComplete={(r) => {
        region.current = r;
        props.onRegionChange({ latitude: r.latitude, longitude: r.longitude, latitudeDelta: r.latitudeDelta });
      }}
      onPress={(e) => {
        if (e.nativeEvent.action !== 'marker-press') props.onMapPress();
      }}>
      {shape && (
        <>
          <Polyline coordinates={shape.coordinates} strokeWidth={8} strokeColor={dark ? '#000000AA' : '#FFFFFF'} zIndex={2} />
          <Polyline coordinates={shape.coordinates} strokeWidth={5} strokeColor={shapeColor} zIndex={3} lineCap="round" lineJoin="round" />
        </>
      )}
      {stops.map((s) => (
        <StopMarker key={s.id} stop={s} selected={s.id === selectedStopId} onPress={props.onStopPress} />
      ))}
      {markers}
    </MapView>
  );
}
