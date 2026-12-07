import { useTranslation } from 'react-i18next';
import { ActivityIndicator, Pressable, StyleSheet, Text, View } from 'react-native';
import { ApiError } from '@/api/client';
import { useTheme } from '@/theme';
import { Icon } from './Icon';

interface Props {
  kind: 'loading' | 'error' | 'empty';
  message?: string;
  error?: Error;
  onRetry?: () => void;
}

/** Stări de încărcare / eroare / listă goală – un singur loc de stilizat. */
export function StateView({ kind, message, error, onRetry }: Props) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  const network = error instanceof ApiError && error.message === 'network';
  const text =
    message ??
    (kind === 'loading' ? t('common.loading') : kind === 'error' ? (network ? t('common.errorNetwork') : t('common.errorGeneric')) : '');
  return (
    <View style={[styles.wrap, { padding: spacing.xxl, gap: spacing.md }]}>
      {kind === 'loading' ? (
        <ActivityIndicator color={colors.primary} />
      ) : (
        <View style={[styles.icon, { backgroundColor: kind === 'error' ? colors.lateSurface : colors.surfaceMuted }]}>
          <Icon name={kind === 'error' ? (network ? 'wifiOff' : 'warning') : 'empty'} size={26} color={kind === 'error' ? colors.late : colors.textMuted} />
        </View>
      )}
      <Text style={[typography.body, { color: colors.textMuted, textAlign: 'center', maxWidth: 300 }]}>{text}</Text>
      {kind === 'error' && onRetry && (
        <Pressable
          onPress={onRetry}
          style={({ pressed }) => ({
            backgroundColor: colors.primary,
            borderRadius: radius.pill,
            paddingHorizontal: spacing.xl,
            paddingVertical: spacing.md,
            opacity: pressed ? 0.85 : 1,
          })}>
          <Text style={[typography.bodyStrong, { color: colors.primaryText }]}>{t('common.retry')}</Text>
        </Pressable>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  wrap: { alignItems: 'center', justifyContent: 'center', flexGrow: 1 },
  icon: { width: 56, height: 56, borderRadius: 28, alignItems: 'center', justifyContent: 'center' },
});
