import { forwardRef, useImperativeHandle } from 'react';
import { StyleSheet, Text, View } from 'react-native';
import { useTheme } from '@/theme';
import type { TransitMapHandle, TransitMapProps } from './types';

/**
 * În browser (expo start --web) nu există hărțile native. Afișăm un fundal simplu, ca să poți lucra la
 * restul interfeței (panoul, căutarea, listele) direct în browser. Pe telefon se folosește harta adevărată.
 */
export const IS_EXPO_GO = false;
export const MAP_ENGINE = 'web (fără hartă)';

export const TransitMap = forwardRef<TransitMapHandle, TransitMapProps>(function WebMap({ vehicles, stops }, ref) {
  const { colors, typography } = useTheme();
  useImperativeHandle(ref, () => ({ flyTo: () => {} }), []);
  return (
    <View style={[StyleSheet.absoluteFill, styles.center, { backgroundColor: colors.surfaceMuted }]}>
      <Text style={[typography.caption, { color: colors.textMuted }]}>
        Previzualizare web · {vehicles.length} autobuze · {stops.length} stații
      </Text>
    </View>
  );
});

const styles = StyleSheet.create({ center: { alignItems: 'center', justifyContent: 'center' } });
