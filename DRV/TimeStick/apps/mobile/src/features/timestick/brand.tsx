import { View, Text } from 'react-native';
import {palette as p} from '@/theme/tokens';
export const TimeStickHeader = ({title,eyebrow}:{title:string;eyebrow:string}) =>
  <View style={{padding:17,gap:5,backgroundColor:p.navy,borderRadius:16}}>
    <Text style={{color:'#81e7de',fontSize:12,fontWeight:'700',letterSpacing:1}}>{title==='Time Stick'?'TIME CARD STUDIO':eyebrow.toUpperCase()}</Text>
    <Text accessibilityRole="header" style={{color:p.white,fontSize:26,fontWeight:'700'}}>{title}</Text>
  </View>;
