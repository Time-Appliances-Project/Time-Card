import { Text, View } from 'react-native';
import { palette as p } from '@/theme/tokens';

export function TimeStickHeader({ title, eyebrow }: { title: string; eyebrow: string }) {
  const main = title === 'Time Stick';
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: 12, padding: 17,
      backgroundColor: p.navy, borderRadius: 16 }}>
      <View style={{ flex: 1, gap: 5 }}>
        <Text style={{ color: '#81e7de', fontSize: 12, fontWeight: '700', letterSpacing: 1 }}>
          {main ? 'TIME CARD STUDIO' : eyebrow.toUpperCase()}
        </Text>
        <Text accessibilityRole="header" style={{ color: p.white, fontSize: 26, fontWeight: '700' }}>{title}</Text>
      </View>
      {main && <img src="./TimeStickMark.svg" alt="" width={35} height={30} />}
    </View>
  );
}
