import { StyleSheet, View } from 'react-native';
import { useTheme } from '@/theme';

export function Separator() {
  const { colors } = useTheme();
  return <View style={{ height: StyleSheet.hairlineWidth, backgroundColor: colors.border }} />;
}
