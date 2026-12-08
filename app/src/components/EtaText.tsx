import { useTranslation } from 'react-i18next';
import { Text, View } from 'react-native';
import type { ArrivalSource } from '@/api/types';
import { useTheme } from '@/theme';
import { arrivalPhase } from '@/utils/format';

/** Timpul până la sosire: cifra mare + „min” mic; „acum” / „în stație” doar pentru autobuzul văzut aproape (vezi arrivalPhase). */
export function EtaText({ etaSec, source, distanceM, compact }: { etaSec: number; source: ArrivalSource; distanceM?: number | null; compact?: boolean }) {
  const { t } = useTranslation();
  const { colors, typography } = useTheme();
  const phase = arrivalPhase({ etaSec, source, distanceM });
  const color = source === 'gps' ? colors.live : colors.text;
  const size = compact ? { fontSize: 17, lineHeight: 20 } : null;
  if (phase === 'atStop') return <Text style={[typography.eta, size, { color }]}>{t('stop.atStop')}</Text>;
  if (phase === 'now') return <Text style={[typography.eta, size, { color }]}>{t('stop.now')}</Text>;
  const min = Math.max(1, Math.round(etaSec / 60));
  return (
    <View style={{ alignItems: 'flex-end' }}>
      <Text style={[typography.eta, size, { color }]}>{min}</Text>
      {!compact && <Text style={[typography.etaUnit, { color: colors.textMuted, marginTop: -2 }]}>{t('stop.minUnit')}</Text>}
    </View>
  );
}
