import { useEffect, type ReactNode } from 'react';
import { StyleSheet, useWindowDimensions, View } from 'react-native';
import { Gesture, GestureDetector } from 'react-native-gesture-handler';
import Animated, { runOnJS, useAnimatedStyle, useSharedValue, withSpring } from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTheme } from '@/theme';

/** Pozițiile panoului: strâns (doar căutarea + un rând), pe jumătate, deschis aproape tot ecranul. */
export type SheetSnap = 'peek' | 'half' | 'full';

interface Props {
  snap: SheetSnap;
  onSnapChange: (s: SheetSnap) => void;
  /** Partea de sus (mânerul + căutarea) – de aici se trage panoul. */
  header: ReactNode;
  /** Conținutul (listă care se derulează). */
  children: ReactNode;
  /** Înălțimea vizibilă în poziția „peek”, fără mâner (implicit 132). */
  peekHeight?: number;
}

const SPRING = { damping: 26, stiffness: 260, mass: 0.9 };

/**
 * Panoul glisant de jos, ca în Google Maps. Se trage de partea de sus; la eliberare se oprește în cea mai
 * apropiată poziție (ținând cont și de viteză – un „flick” sare la poziția următoare).
 * Implementare proprie pe Reanimated + Gesture Handler (deja în proiect), fără dependențe noi.
 */
export function MapSheet({ snap, onSnapChange, header, children, peekHeight = 132 }: Props) {
  const { colors, radius, shadow } = useTheme();
  const { height } = useWindowDimensions();
  const insets = useSafeAreaInsets();

  // translateY = cât e coborât panoul față de poziția „full” (0 = deschis complet)
  const fullTop = insets.top + 56;
  const sheetHeight = height - fullTop;
  const positions: Record<SheetSnap, number> = {
    full: 0,
    half: Math.max(0, sheetHeight - height * 0.48),
    peek: Math.max(0, sheetHeight - peekHeight - 18),
  };
  const y = useSharedValue(positions[snap]);
  const start = useSharedValue(0);

  useEffect(() => {
    y.value = withSpring(positions[snap], SPRING);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [snap, height, insets.top]);

  const pFull = positions.full, pHalf = positions.half, pPeek = positions.peek;
  const pan = Gesture.Pan()
    .activeOffsetY([-6, 6])
    .onBegin(() => {
      start.value = y.value;
    })
    .onUpdate((e) => {
      y.value = Math.min(pPeek + 40, Math.max(pFull - 20, start.value + e.translationY));
    })
    .onEnd((e) => {
      // proiectăm poziția după viteză (≈ 0,15 s), apoi alegem cea mai apropiată oprire
      const projected = y.value + e.velocityY * 0.15;
      const stops: [SheetSnap, number][] = [['full', pFull], ['half', pHalf], ['peek', pPeek]];
      let best = stops[0];
      for (const s of stops) if (Math.abs(s[1] - projected) < Math.abs(best[1] - projected)) best = s;
      y.value = withSpring(best[1], { ...SPRING, velocity: e.velocityY });
      runOnJS(onSnapChange)(best[0]);
    });

  const style = useAnimatedStyle(() => ({ transform: [{ translateY: y.value }] }));

  return (
    <Animated.View
      style={[
        styles.sheet,
        shadow('floating'),
        { top: fullTop, height: sheetHeight, backgroundColor: colors.surface, borderTopLeftRadius: radius.xl, borderTopRightRadius: radius.xl },
        style,
      ]}>
      <GestureDetector gesture={pan}>
        <View>
          <View style={styles.handleWrap} accessibilityRole="adjustable" accessibilityLabel="panou">
            <View style={[styles.handle, { backgroundColor: colors.border }]} />
          </View>
          {header}
        </View>
      </GestureDetector>
      {/* conținutul se derulează; spațiul de jos ține cont de poziția panoului */}
      <View style={[styles.body, { paddingBottom: snap === 'full' ? insets.bottom : positions[snap] + insets.bottom }]}>{children}</View>
    </Animated.View>
  );
}

const styles = StyleSheet.create({
  sheet: { position: 'absolute', left: 0, right: 0, overflow: 'hidden' },
  handleWrap: { alignItems: 'center', paddingTop: 8, paddingBottom: 6 },
  handle: { width: 40, height: 5, borderRadius: 3 },
  body: { flex: 1 },
});
