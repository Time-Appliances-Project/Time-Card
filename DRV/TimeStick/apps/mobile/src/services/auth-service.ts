import { appleCall } from '../../../studio/native';

const origin='https://api.ispcs.app';
let session='';
export type Profile={id:string;name:string;email:string;affiliation:string;country:string};
export async function request<T>(path:string, {method='GET',body=''}={} as {method?:string;body?:string}):Promise<T> {
  const login = path==='/v1/auth/password/sign-in';
  if (!login && (!session || (path!=='/v1/auth/logout' &&
    !/^\/v1\/events\/ispcs-202[67]\/timestick\/(?:contest|orders)(?:[/?]|$)/.test(path))))
    throw Error('Sign in with your ISPCS account first.');
  const token=login?'':session;
  if ((window as any).webkit?.messageHandlers?.timeStick) {
    const text=await appleCall('community',path,method,body,token);
    return text?JSON.parse(text):undefined;
  }
  const abort=new AbortController(), timer=setTimeout(()=>abort.abort(),18000);
  try {
    const result=await fetch(origin+path,{method,body:body||undefined,redirect:'error',credentials:'omit',
      cache:'no-store',signal:abort.signal,headers:{'Content-Type':'application/json',
        ...(token?{Authorization:'Bearer '+token}:{})}});
    if(!result.ok) throw Error(result.status===401?'Please check your ISPCS sign-in.':'ISPCS request failed ('+result.status+').');
    const text=await result.text();
    return text?JSON.parse(text):undefined;
  } finally {clearTimeout(timer);}
}
export async function login(email:string,password:string,eventId:string) {
  const {accessToken,profile}=await request<{accessToken:string;profile:Profile}>('/v1/auth/password/sign-in',
    {method:'POST',body:JSON.stringify({email:email.trim(),password,eventId})});
  if(!accessToken||!profile?.id) throw Error('Unable to verify ISPCS account.');
  session=accessToken;
  return profile;
}
export async function logout() {
  const pending=request('/v1/auth/logout',{method:'POST',body:JSON.stringify({deviceToken:null})});
  session='';
  await pending;
}
