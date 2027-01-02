import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import {View, Text} from 'react-native';
import {Account,SignIn} from '@/state/event-context';
import {logout,type Profile} from '@/services/auth-service';
import {ActionButton} from '@/components/forms';
import {router,useRoute} from './router';
import Device from '@/app/timestick';
import Contest from '@/app/timestick-contest';
import Request from '@/app/timestick-request';
import TimeNIC from '@/app/time-nic';

function Workspace() {
  const {pathname}=useRoute();
  const [viewer,setViewer]=useState<Profile|null>(null), [id,setId]=useState('ispcs-2027');
  const [notice,setNotice]=useState('');
  return <Account.Provider value={{event:{id},viewer}}>
    {pathname!=='/timestick' || viewer ? <View style={{flexDirection:'row',gap:10,padding:10,alignItems:'center',justifyContent:'space-between'}}>
      {pathname!=='/timestick'?<ActionButton label="‹ Back" kind="secondary" onPress={router.back}/>:null}
      {viewer?<ActionButton label="Sign out of ISPCS" kind="secondary" onPress={()=>{
        setViewer(null);
        logout().catch(()=>setNotice('Signed out locally. ISPCS could not confirm sign-out.'));
      }}/>:null}
    </View>:null}
    {notice?<Text>{notice}</Text>:null}
    {pathname==='/sign-in'?<SignIn done={(profile,event)=>{setViewer(profile);setId(event);setNotice('');}}/>:
     pathname==='/timestick-contest'?<Contest/>:pathname==='/timestick-request'?<Request/>:
     pathname==='/time-nic'?<TimeNIC/>:<Device/>}
  </Account.Provider>;
}
createRoot(document.getElementById('root')!).render(<Workspace/>);
