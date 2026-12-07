import { Pressable, Text } from 'react-native';
import { useTheme } from '@/theme';
import { tap } from '@/utils/haptics';
import { Icon, type IconName } from '../Icon';

/** Buton rotund plutitor pe hartă: cu iconiță (ex. „locația mea”) sau cu text scurt (ex. „3D”). */
export function MapFab({ icon, text, onPress, label, active }: { icon?: IconName; text?: string; onPress: () => void; label: string; active?: boolean }) {
  const { colors, typography, shadow } = useTheme();
  const fg = active ? colors.primaryText : colors.primary;
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={label}
      onPress={() => {
        tap();
        onPress();
      }}
      style={({ pressed }) => [
        shadow('floating'),
        {
          width: 46,
          height: 46,
          borderRadius: 23,
          backgroundColor: active ? colors.primary : colors.surface,
          alignItems: 'center',
          justifyContent: 'center',
          transform: [{ scale: pressed ? 0.94 : 1 }],
        },
      ]}>
      {icon ? <Icon name={icon} size={20} color={fg} /> : <Text style={[typography.bodyStrong, { color: fg }]}>{text}</Text>}
    </Pressable>
  );
}
