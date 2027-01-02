import {View,Pressable,Switch,TextInput, type TextInputProps} from 'react-native';
import {Text} from './text';
import {palette as p} from '@/theme/tokens';

type Action = {label:string;kind?:string;icon?:string;onPress:()=>void;disabled?:boolean;loading?:boolean};
export function ActionButton({label,onPress,kind,disabled,loading}:Action) {
  const secondary=kind==='secondary';
  return <Pressable accessibilityRole="button" accessibilityLabel={label} onPress={onPress}
    disabled={disabled||loading} style={({pressed})=>({
      flexShrink:1,minHeight:44,borderRadius:12,paddingVertical:10,paddingHorizontal:15,
      backgroundColor:secondary?'#e4edf6':kind==='danger'?p.danger:p.teal,
      alignItems:'center',justifyContent:'center',opacity:disabled||loading?0.5:pressed?0.8:1
    })}>
    <Text style={{fontWeight:'700',textAlign:'center',color:secondary?p.navy:p.white,fontSize:15}}>{loading?'Working…':label}</Text>
  </Pressable>;
}
export function FormField({label,hint,style,...props}:TextInputProps & {label:string;hint?:string}) {
  return <View style={{gap:5,flexShrink:1}}>
    <Text style={{color:p.ink,fontWeight:'600'}}>{label}</Text>
    <TextInput accessibilityLabel={label} style={[{backgroundColor:p.surface,borderWidth:1,borderColor:p.line,
      borderRadius:10,color:p.ink,minHeight:props.multiline?85:44,padding:10,fontSize:16},style]} {...props}/>
    {hint?<Text style={{color:p.muted,fontSize:13}}>{hint}</Text>:null}
  </View>;
}
export function ToggleField({label,caption,...props}:{label:string;caption?:string;value:boolean;onValueChange:(v:boolean)=>void;disabled?:boolean}) {
  return <View style={{flexDirection:'row',gap:12,alignItems:'center'}}>
    <View style={{flex:1,gap:4}}><Text style={{color:p.ink,fontWeight:'600'}}>{label}</Text>
    {caption?<Text style={{color:p.muted}}>{caption}</Text>:null}</View>
    <Switch accessibilityLabel={label} {...props}/>
  </View>;
}
