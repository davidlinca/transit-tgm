import { useTranslation } from 'react-i18next';
import { Text, View } from 'react-native';
import type { ArrivalSource } from '@/api/types';
import { useTheme } from '@/theme';

/** Timpul până la sosire: cifra mare + „min” mic; „acum” sub un minut. */
export function EtaText({ etaSec, source, compact }: { etaSec: number; source: ArrivalSource; compact?: boolean }) {
  const { t } = useTranslation();
  const { colors, typography } = useTheme();
  const min = Math.floor(etaSec / 60);
  const color = source === 'gps' ? colors.live : colors.text;
  const size = compact ? { fontSize: 17, lineHeight: 20 } : null;
  if (min < 1) return <Text style={[typography.eta, size, { color }]}>{t('stop.now')}</Text>;
  return (
    <View style={{ alignItems: 'flex-end' }}>
      <Text style={[typography.eta, size, { color }]}>{min}</Text>
      {!compact && <Text style={[typography.etaUnit, { color: colors.textMuted, marginTop: -2 }]}>{t('stop.minUnit')}</Text>}
    </View>
  );
}
