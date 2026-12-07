import { memo } from 'react';
import { Marker } from 'react-native-maps';
import type { Vehicle } from '@/api/types';
import { tap } from '@/utils/haptics';
import { useTrackChanges } from './useTrackChanges';
import { VehicleBadge } from './VehicleBadge';

/** Autobuzul pe harta react-native-maps (Expo Go). */
export const VehicleMarker = memo(function VehicleMarker({
  vehicle,
  selected,
  dimmed,
  onPress,
}: {
  vehicle: Vehicle;
  selected: boolean;
  dimmed: boolean;
  onPress: (v: Vehicle) => void;
}) {
  const track = useTrackChanges(vehicle.routeColor, vehicle.routeShortName, selected, dimmed, vehicle.bearing !== null);
  return (
    <Marker
      coordinate={{ latitude: vehicle.lat, longitude: vehicle.lon }}
      anchor={{ x: 0.5, y: 0.5 }}
      onPress={(e) => {
        e.stopPropagation();
        tap();
        onPress(vehicle);
      }}
      tracksViewChanges={track}
      zIndex={selected ? 100 : 10}>
      <VehicleBadge vehicle={vehicle} selected={selected} dimmed={dimmed} />
    </Marker>
  );
});
