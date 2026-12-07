import type { NearbyStop, ShapeResponse, Vehicle } from '@/api/types';

export type MapMode = '2d' | '3d';

export interface MapRegion {
  latitude: number;
  longitude: number;
  latitudeDelta: number;
}

/**
 * Contractul comun pentru cele două hărți:
 * - MapLibre + OpenFreeMap (development build) – hartă vectorială, 2D/3D cu clădiri
 * - react-native-maps (Expo Go) – hartă nativă Apple/Google, ca rezervă
 * Ecranul hărții lucrează doar cu aceste props, indiferent de motor.
 */
export interface TransitMapProps {
  vehicles: Vehicle[];
  stops: NearbyStop[];
  shape: ShapeResponse | undefined;
  shapeColor: string;
  selectedVehicleId: string | undefined;
  selectedStopId: string | undefined;
  /** Când un autobuz e selectat, celelalte linii se estompează. */
  focusRouteId: string | undefined;
  showUserLocation: boolean;
  mode: MapMode;
  dark: boolean;
  initialCenter: { latitude: number; longitude: number };
  onVehiclePress: (v: Vehicle) => void;
  onStopPress: (s: NearbyStop) => void;
  onMapPress: () => void;
  onRegionChange: (r: MapRegion) => void;
}

export interface TransitMapHandle {
  flyTo: (latitude: number, longitude: number, zoom?: number) => void;
}
