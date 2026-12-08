import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, TextInput, View } from 'react-native';
import { useTheme } from '@/theme';
import { Icon } from '../Icon';

interface Props {
  value: string;
  onChange: (v: string) => void;
  onFocus: () => void;
  /** Butonul „înapoi” din stânga (când e deschisă o linie/stație sau se caută). */
  onBack?: () => void;
}

/** Câmpul de căutare din capul panoului. */
export function SearchField({ value, onChange, onFocus, onBack }: Props) {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  return (
    <View style={[styles.wrap, { backgroundColor: colors.surfaceMuted, borderRadius: radius.md, marginHorizontal: spacing.lg, paddingHorizontal: spacing.md, gap: spacing.sm }]}>
      {onBack ? (
        <Pressable onPress={onBack} hitSlop={10} accessibilityRole="button" accessibilityLabel={t('common.back', { defaultValue: 'Înapoi' })}>
          <Icon name="back" size={20} color={colors.text} />
        </Pressable>
      ) : (
        <Icon name="search" size={18} color={colors.textMuted} />
      )}
      <TextInput
        value={value}
        onChangeText={onChange}
        onFocus={onFocus}
        placeholder={t('search.placeholder')}
        placeholderTextColor={colors.textMuted}
        style={[typography.body, styles.input, { color: colors.text }]}
        returnKeyType="search"
        autoCorrect={false}
        autoCapitalize="none"
        clearButtonMode="never"
        accessibilityLabel={t('search.placeholder')}
      />
      {!!value && (
        <Pressable onPress={() => onChange('')} hitSlop={10} accessibilityRole="button" accessibilityLabel={t('common.close')}>
          <Icon name="close" size={18} color={colors.textMuted} />
        </Pressable>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  wrap: { flexDirection: 'row', alignItems: 'center', height: 44 },
  input: { flex: 1, paddingVertical: 0 },
});
