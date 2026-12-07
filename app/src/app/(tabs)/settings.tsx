import type { ReactNode } from 'react';
import { useTranslation } from 'react-i18next';
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { API_URL } from '@/api/client';
import { Icon, type IconName } from '@/components/Icon';
import { LiveDot } from '@/components/LiveDot';
import { MAP_ENGINE } from '@/components/map/TransitMap';
import { StateView } from '@/components/StateView';
import { useAlerts, useHealth } from '@/hooks/data';
import { LANGUAGES, type Language } from '@/i18n';
import { useTheme } from '@/theme';
import { tap } from '@/utils/haptics';

/** Setări + diagnostic: limbă, starea serverului și a colectorului, alerte. */
export default function SettingsScreen() {
  const { t, i18n } = useTranslation();
  const { colors, spacing, radius, typography, shadow } = useTheme();
  const health = useHealth();
  const alerts = useAlerts();
  const c = health.data?.collector;

  const Card = ({ icon, title, children }: { icon: IconName; title: string; children: ReactNode }) => (
    <View style={[shadow('card'), { backgroundColor: colors.surface, borderRadius: radius.lg, padding: spacing.lg, gap: spacing.md }]}>
      <View style={[styles.row, { gap: spacing.sm }]}>
        <Icon name={icon} size={16} color={colors.primary} />
        <Text style={[typography.overline, { color: colors.textMuted }]}>{title}</Text>
      </View>
      {children}
    </View>
  );
  const Row = ({ k, v }: { k: string; v: string }) => (
    <View style={[styles.row, { justifyContent: 'space-between', gap: spacing.md }]}>
      <Text style={[typography.body, { color: colors.textMuted }]}>{k}</Text>
      <Text style={[typography.bodyStrong, { color: colors.text, flexShrink: 1, textAlign: 'right' }]} numberOfLines={1}>
        {v}
      </Text>
    </View>
  );

  return (
    <ScrollView contentContainerStyle={{ padding: spacing.lg, paddingTop: spacing.xs, gap: spacing.lg }}>
      <Card icon="language" title={t('settings.language')}>
        <View style={[styles.segment, { backgroundColor: colors.surfaceMuted, borderRadius: radius.md, padding: 3 }]}>
          {(Object.keys(LANGUAGES) as Language[]).map((lng) => {
            const active = i18n.language === lng;
            return (
              <Pressable
                key={lng}
                onPress={() => {
                  tap();
                  void i18n.changeLanguage(lng);
                }}
                style={[styles.segmentItem, { borderRadius: radius.md - 2, backgroundColor: active ? colors.surface : 'transparent' }, active && shadow('card')]}>
                <Text style={[typography.bodyStrong, { color: active ? colors.text : colors.textMuted }]}>{LANGUAGES[lng].label}</Text>
              </Pressable>
            );
          })}
        </View>
      </Card>

      <Card icon="server" title={t('settings.status')}>
        {health.error && !health.data ? (
          <StateView kind="error" error={health.error} onRetry={health.refresh} />
        ) : c ? (
          <>
            <View style={[styles.row, { gap: spacing.sm }]}>
              {c.ok ? <LiveDot color={colors.live} /> : <Icon name="warning" size={16} color={colors.danger} />}
              <Text style={[typography.bodyStrong, { color: c.ok ? colors.live : colors.danger }]}>
                {c.ok ? t('settings.statusOk') : t('settings.statusStale')}
              </Text>
            </View>
            <Row k={t('settings.source')} v={c.source} />
            <Row k={t('settings.vehicles')} v={String(c.vehicles)} />
            <Row k={t('settings.positions')} v={c.positionsInDb.toLocaleString(i18n.language)} />
            <Row k={t('settings.lastUpdate')} v={c.secondsSinceSuccess === null ? '–' : t('settings.secondsAgo', { count: c.secondsSinceSuccess })} />
          </>
        ) : (
          <StateView kind="loading" />
        )}
        <Row k={t('settings.server')} v={API_URL.replace(/^https?:\/\//, '')} />
        <Row k={t('settings.mapEngine')} v={MAP_ENGINE} />
      </Card>

      <Card icon="warning" title={t('settings.alerts')}>
        {(alerts.data ?? []).length === 0 ? (
          <Text style={[typography.body, { color: colors.textMuted }]}>{t('settings.noAlerts')}</Text>
        ) : (
          alerts.data!.map((a) => (
            <View key={a.id} style={{ gap: spacing.xxs }}>
              {!!a.title && <Text style={[typography.bodyStrong, { color: colors.text }]}>{a.title}</Text>}
              {!!a.description && <Text style={[typography.body, { color: colors.textMuted }]}>{a.description}</Text>}
            </View>
          ))
        )}
      </Card>

      <Text style={[typography.caption, { color: colors.textMuted, textAlign: 'center', paddingHorizontal: spacing.lg }]}>
        {t('settings.disclaimer')}
      </Text>
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center' },
  segment: { flexDirection: 'row' },
  segmentItem: { flex: 1, alignItems: 'center', paddingVertical: 8 },
});
