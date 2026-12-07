import { memo } from 'react';
import { StyleSheet, View } from 'react-native';
import { Marker } from 'react-native-maps';
import type { NearbyStop } from '@/api/types';
import { useTheme } from '@/theme';
import { tap } from '@/utils/haptics';
import { useTrackChanges } from './useTrackChanges';

/** Stația pe hartă: un punct cu inel; mai mare când e selectată. */
export const StopMarker = memo(function StopMarker({
  stop,
  selected,
  onPress,
}: {
  stop: NearbyStop;
  selected: boolean;
  onPress: (s: NearbyStop) => void;
}) {
  const { colors } = useTheme();
  const track = useTrackChanges(selected, colors.mapStop);
  const d = selected ? 20 : 13;
  return (
    <Marker
      coordinate={{ latitude: stop.lat, longitude: stop.lon }}
      anchor={{ x: 0.5, y: 0.5 }}
      onPress={(e) => {
        e.stopPropagation();
        tap();
        onPress(stop);
      }}
      tracksViewChanges={track}
      zIndex={selected ? 50 : 1}>
      <View style={styles.box}>
        <View
          style={{
            width: d,
            height: d,
            borderRadius: d / 2,
            backgroundColor: selected ? colors.primary : colors.surface,
            borderWidth: selected ? 4 : 3,
            borderColor: selected ? colors.surface : colors.mapStop,
          }}
        />
      </View>
    </Marker>
  );
});

const styles = StyleSheet.create({
  box: { width: 28, height: 28, alignItems: 'center', justifyContent: 'center' },
});
