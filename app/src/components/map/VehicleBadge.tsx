import { StyleSheet, Text, View } from 'react-native';
import type { Vehicle } from '@/api/types';
import { fonts, useTheme } from '@/theme';

export const VEHICLE_BADGE_SIZE = 56;

/**
 * Cum arată un autobuz pe hartă: cerc în culoarea liniei, numărul liniei și un vârf pentru direcție.
 * Folosit de ambele motoare de hartă – îl redesenezi o singură dată.
 */
export function VehicleBadge({ vehicle, selected, dimmed }: { vehicle: Vehicle; selected: boolean; dimmed: boolean }) {
  const { colors } = useTheme();
  const bg = vehicle.routeColor ?? colors.routeFallback;
  const label = vehicle.routeShortName ?? '?';
  const d = selected ? 38 : 30;
  return (
    <View style={[styles.box, { opacity: dimmed ? 0.35 : 1 }]}>
      {vehicle.bearing !== null && (
        <View style={[StyleSheet.absoluteFill, styles.center, { transform: [{ rotate: `${vehicle.bearing}deg` }] }]}>
          <View style={[styles.arrow, { borderBottomColor: bg, marginBottom: d + 2 }]} />
        </View>
      )}
      <View
        style={[
          styles.circle,
          {
            width: d,
            height: d,
            borderRadius: d / 2,
            backgroundColor: bg,
            borderColor: selected ? colors.text : '#FFFFFF',
            borderWidth: selected ? 3 : 2.5,
          },
        ]}>
        <Text
          style={[styles.label, { color: vehicle.routeTextColor ?? '#FFFFFF', fontSize: label.length > 2 ? 10 : 12 }]}
          numberOfLines={1}
          adjustsFontSizeToFit>
          {label}
        </Text>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  box: { width: VEHICLE_BADGE_SIZE, height: VEHICLE_BADGE_SIZE, alignItems: 'center', justifyContent: 'center' },
  center: { alignItems: 'center', justifyContent: 'center' },
  circle: {
    alignItems: 'center',
    justifyContent: 'center',
    paddingHorizontal: 2,
    shadowColor: '#000',
    shadowOpacity: 0.3,
    shadowRadius: 3,
    shadowOffset: { width: 0, height: 1 },
    elevation: 4,
  },
  arrow: {
    width: 0,
    height: 0,
    borderLeftWidth: 6,
    borderRightWidth: 6,
    borderBottomWidth: 8,
    borderLeftColor: 'transparent',
    borderRightColor: 'transparent',
  },
  label: { fontFamily: fonts.extrabold },
});
