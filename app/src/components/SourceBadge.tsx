import { useTranslation } from 'react-i18next';
import { StyleSheet, Text, View } from 'react-native';
import type { ArrivalSource } from '@/api/types';
import { useTheme } from '@/theme';
import { Icon } from './Icon';
import { LiveDot } from './LiveDot';

/** Marchează vizibil de unde vine un timp de sosire: GPS (live), estimat după întoarcere, orar sau neconfirmat. Regulă din brief: „ETA transparent”. */
export function SourceBadge({ source }: { source: ArrivalSource }) {
  const { t } = useTranslation();
  const { colors, radius, typography } = useTheme();
  const live = source === 'gps';
  return (
    <View
      accessibilityLabel={t(`source.${source}Hint`)}
      style={[styles.wrap, { backgroundColor: live ? colors.liveSurface : colors.scheduleSurface, borderRadius: radius.pill }]}>
      {live ? <LiveDot color={colors.live} size={6} /> : <Icon name="time" size={11} color={colors.schedule} />}
      <Text style={[typography.caption, { color: live ? colors.live : colors.schedule }]}>{t(`source.${source}`)}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  wrap: { flexDirection: 'row', alignItems: 'center', gap: 5, paddingHorizontal: 8, paddingVertical: 3, alignSelf: 'flex-start' },
});
