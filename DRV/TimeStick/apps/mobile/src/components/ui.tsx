import {View, ScrollView, type ViewProps} from 'react-native';
import {palette as p} from '@/theme/tokens';
export const Card = ({style,...props}:ViewProps) =>
  <View style={[{backgroundColor:p.surface,padding:16,gap:12,borderRadius:16,borderWidth:1,borderColor:p.line},style]} {...props}/>;
export const Screen = ({children,style}:ViewProps) =>
  <ScrollView style={{flex:1}} contentContainerStyle={[{padding:14,gap:14,width:'100%',alignSelf:'center',maxWidth:1200,paddingBottom:52},style]}
    keyboardShouldPersistTaps="handled">{children}</ScrollView>;
