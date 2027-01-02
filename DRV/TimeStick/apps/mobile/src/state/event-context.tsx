import {useState,createContext,useContext} from 'react';
import {Text} from 'react-native';
import {ActionButton,FormField} from '@/components/forms';
import {Screen,Card} from '@/components/ui';
import {Choices} from '@/features/timestick/components';
import {login, type Profile} from '@/services/auth-service';
import {router} from 'expo-router';

export const Account=createContext({event:{id:'ispcs-2027'},viewer:null as Profile|null});
export const useEvent=()=>useContext(Account);
export function SignIn({done}:{done:(viewer:Profile,id:string)=>void}) {
  const [id,edition]=useState(useEvent().event.id), [email,setEmail]=useState(''),[password,setPassword]=useState('');
  const [error,setError]=useState(''),[busy,setBusy]=useState(false);
  return <Screen><Card>
    <Text style={{fontWeight:'700',fontSize:21}}>ISPCS community</Text>
    <Text>Only needed for the leaderboard and Time Stick requests. Sign in at api.ispcs.app with your conference account. Studio keeps this session in memory only.</Text>
    <Choices label="Conference" value={id} onChange={edition} values={['2027','2026'].map(year=>({label:year,value:'ispcs-'+year}))}/>
    <FormField label="Email" keyboardType="email-address" value={email} autoCapitalize="none" onChangeText={setEmail}/>
    <FormField label="Password" secureTextEntry value={password} onChangeText={setPassword}/>
    {error?<Text accessibilityRole="alert">{error}</Text>:null}
    <ActionButton label="Sign in" loading={busy} disabled={!email.trim()||!password} onPress={async()=>{
      setBusy(true);
      try{const viewer=await login(email,password,id);done(viewer,id);router.back();}
      catch(e){setError(e instanceof Error?e.message:'Sign-in failed.');}
      finally{setBusy(false);}
    }}/>
  </Card></Screen>;
}
