import type { ReactNode } from 'react';
import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { useTheme } from '@/theme';
import { tap } from '@/utils/haptics';
import { Icon } from '../Icon';

interface Props {
  leading?: ReactNode;
  overline?: string;
  title: string;
  subtitle?: string;
  children?: ReactNode;
  actionLabel?: string;
  onAction?: () => void;
  onClose?: () => void;
}

/** Cardul plutitor de jos de pe hartă (autobuz selectat, stație selectată, cea mai apropiată stație). */
export function BottomCard({ leading, overline, title, subtitle, children, actionLabel, onAction, onClose }: Props) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography, shadow } = useTheme();
  return (
    <View style={[shadow('floating'), { backgroundColor: colors.surface, borderRadius: radius.xl, padding: spacing.lg, gap: spacing.md }]}>
      <View style={[styles.row, { gap: spacing.md }]}>
        {leading}
        <View style={styles.flex}>
          {!!overline && <Text style={[typography.overline, { color: colors.primary, marginBottom: 2 }]}>{overline}</Text>}
          <Text style={[typography.heading, { color: colors.text }]} numberOfLines={1}>
            {title}
          </Text>
          {!!subtitle && (
            <Text style={[typography.caption, { color: colors.textMuted, marginTop: 2 }]} numberOfLines={1}>
              {subtitle}
            </Text>
          )}
        </View>
        {onClose && (
          <Pressable
            onPress={onClose}
            hitSlop={12}
            accessibilityRole="button"
            accessibilityLabel={t('common.close')}
            style={[styles.close, { backgroundColor: colors.surfaceMuted }]}>
            <Icon name="close" size={16} color={colors.textMuted} />
          </Pressable>
        )}
      </View>
      {children}
      {actionLabel && onAction && (
        <Pressable
          onPress={() => {
            tap();
            onAction();
          }}
          style={({ pressed }) => [
            styles.action,
            { backgroundColor: colors.primary, borderRadius: radius.md, paddingVertical: spacing.md, opacity: pressed ? 0.85 : 1 },
          ]}>
          <Text style={[typography.bodyStrong, { color: colors.primaryText }]}>{actionLabel}</Text>
          <Icon name="chevron" size={16} color={colors.primaryText} />
        </Pressable>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center' },
  flex: { flex: 1 },
  close: { width: 28, height: 28, borderRadius: 14, alignItems: 'center', justifyContent: 'center' },
  action: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 4 },
});
