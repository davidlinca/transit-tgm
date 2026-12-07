import { router } from 'expo-router';
import { useTranslation } from 'react-i18next';
import { FlatList, RefreshControl, Text, View } from 'react-native';
import { Icon } from '@/components/Icon';
import { StateView } from '@/components/StateView';
import { StopRow } from '@/components/StopRow';
import { useNearbyStops } from '@/hooks/data';
import { CITY_CENTER, useUserLocation } from '@/hooks/useUserLocation';
import { useTheme } from '@/theme';

export default function StopsScreen() {
  const { t } = useTranslation();
  const { colors, spacing, radius, typography } = useTheme();
  const location = useUserLocation();
  const noLocation = location.status === 'denied' || location.status === 'error';
  const center = location.coords ?? (noLocation ? CITY_CENTER : null);
  const stops = useNearbyStops(center, 800);

  if (!center || stops.loading) return <StateView kind="loading" />;
  if (stops.error && !stops.data) return <StateView kind="error" error={stops.error} onRetry={stops.refresh} />;

  return (
    <FlatList
      data={stops.data ?? []}
      keyExtractor={(s) => s.id}
      contentContainerStyle={{ padding: spacing.lg, paddingTop: spacing.xs, gap: spacing.md, flexGrow: 1 }}
      renderItem={({ item }) => (
        <StopRow stop={item} onPress={() => router.push({ pathname: '/stop/[id]', params: { id: item.id, name: item.name } })} />
      )}
      ListHeaderComponent={
        <View style={{ gap: spacing.md }}>
          <Text style={[typography.caption, { color: colors.textMuted }]}>{t('stops.subtitle')}</Text>
          {noLocation && (
            <View style={{ flexDirection: 'row', gap: spacing.sm, alignItems: 'center', backgroundColor: colors.lateSurface, padding: spacing.md, borderRadius: radius.md }}>
              <Icon name="info" size={18} color={colors.late} />
              <Text style={[typography.caption, { color: colors.text, flex: 1 }]}>{t('stops.nearCenter')}</Text>
            </View>
          )}
        </View>
      }
      ListEmptyComponent={<StateView kind="empty" message={t('stops.empty')} />}
      refreshControl={<RefreshControl refreshing={stops.refreshing} onRefresh={stops.refresh} tintColor={colors.primary} />}
    />
  );
}
