import Constants, { ExecutionEnvironment } from 'expo-constants';
import type { ComponentType, Ref } from 'react';
import type { TransitMapHandle, TransitMapProps } from './types';

/** Rulăm în Expo Go? Acolo nu există MapLibre (modul nativ), deci folosim harta de rezervă. */
export const IS_EXPO_GO = Constants.executionEnvironment === ExecutionEnvironment.StoreClient;

/** Ce motor de hartă rulează – afișat în Setări. */
export const MAP_ENGINE = IS_EXPO_GO ? 'react-native-maps (Expo Go)' : 'MapLibre · OpenFreeMap';

type MapComponent = ComponentType<TransitMapProps & { ref?: Ref<TransitMapHandle> }>;

// `require` condiționat: modulul MapLibre nu e încărcat deloc în Expo Go.
export const TransitMap: MapComponent = IS_EXPO_GO
  ? require('./NativeTransitMap').default
  : require('./MapLibreTransitMap').default;
