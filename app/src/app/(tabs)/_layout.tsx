import { Tabs } from 'expo-router';
import { useTranslation } from 'react-i18next';
import { TabIcon } from '@/components/TabIcon';
import { fonts, useTheme } from '@/theme';

export default function TabsLayout() {
  const { t } = useTranslation();
  const { colors, typography } = useTheme();
  return (
    <Tabs
      screenOptions={{
        tabBarActiveTintColor: colors.primary,
        tabBarInactiveTintColor: colors.textMuted,
        tabBarStyle: { backgroundColor: colors.surface, borderTopColor: colors.border },
        tabBarLabelStyle: { fontFamily: fonts.semibold, fontSize: 11 },
        headerStyle: { backgroundColor: colors.background },
        headerShadowVisible: false,
        headerTitleAlign: 'left',
        headerTitleStyle: { ...typography.title, color: colors.text },
        sceneStyle: { backgroundColor: colors.background },
      }}>
      <Tabs.Screen
        name="index"
        options={{
          title: t('tabs.map'),
          headerShown: false,
          tabBarIcon: ({ color, focused }) => <TabIcon name="map" color={color} focused={focused} />,
        }}
      />
      <Tabs.Screen
        name="stops"
        options={{
          title: t('stops.title'),
          tabBarLabel: t('tabs.stops'),
          tabBarIcon: ({ color, focused }) => <TabIcon name="stops" color={color} focused={focused} />,
        }}
      />
      <Tabs.Screen
        name="settings"
        options={{
          title: t('tabs.settings'),
          tabBarIcon: ({ color, focused }) => <TabIcon name="settings" color={color} focused={focused} />,
        }}
      />
    </Tabs>
  );
}
