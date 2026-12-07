import type { ReactNode } from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { useTheme } from '@/theme';

interface Props {
  leading?: ReactNode;
  title: string;
  subtitle?: string;
  actionLabel?: string;
  onAction?: () => void;
  onClose: () => void;
}

/** Cardul care apare jos pe hartă când selectezi un autobuz sau o stație. */
export function InfoCard({ leading, title, subtitle, actionLabel, onAction, onClose }: Props) {
  const { colors, spacing, radius, typography } = useTheme();
  return (
    <View
      style={[
        styles.card,
        { backgroundColor: colors.surface, borderRadius: radius.lg, padding: spacing.lg, gap: spacing.md, margin: spacing.lg },
      ]}>
      <View style={[styles.row, { gap: spacing.md }]}>
        {leading}
        <View style={styles.flex}>
          <Text style={[typography.heading, { color: colors.text }]} numberOfLines={1}>
            {title}
          </Text>
          {!!subtitle && <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]}>{subtitle}</Text>}
        </View>
        <Pressable onPress={onClose} hitSlop={12} accessibilityRole="button" accessibilityLabel="close">
          <Text style={[typography.heading, { color: colors.textMuted }]}>✕</Text>
        </Pressable>
      </View>
      {actionLabel && onAction && (
        <Pressable
          onPress={onAction}
          style={{ backgroundColor: colors.primary, borderRadius: radius.md, paddingVertical: spacing.md, alignItems: 'center' }}>
          <Text style={[typography.bodyStrong, { color: colors.primaryText }]}>{actionLabel}</Text>
        </Pressable>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  card: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    shadowColor: '#000',
    shadowOpacity: 0.15,
    shadowRadius: 12,
    shadowOffset: { width: 0, height: 4 },
    elevation: 6,
  },
  row: { flexDirection: 'row', alignItems: 'center' },
  flex: { flex: 1 },
});
