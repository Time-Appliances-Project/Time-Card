import {useEffect, useSyncExternalStore} from 'react';
type Route = {pathname:string;params?:Record<string,string>};
const stack: Route[]=[{pathname:'/timestick'}];
const listeners=new Set<()=>void>();
function changed(){listeners.forEach(fn=>fn());}
export const router = {
  push(path:string|Route){stack.push(typeof path==='string'?{pathname:path}:path);changed();},
  back(){if(stack.length>1) stack.pop();changed();}
};
const subscribe=(fn:()=>void)=>{listeners.add(fn);return ()=>{listeners.delete(fn);};};
export const useRoute=()=>useSyncExternalStore(subscribe,()=>stack[stack.length-1]);
export function useLocalSearchParams<T=Record<string,string>>() {return (useRoute().params??{}) as T;}
export const useFocusEffect = (work:()=>void|(()=>void)) => useEffect(work,[work]);
export const Stack = {Screen:()=>null};
