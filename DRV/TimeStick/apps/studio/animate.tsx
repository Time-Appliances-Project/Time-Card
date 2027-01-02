import React,{useMemo,useReducer} from 'react';

export const Easing = { linear:(v:number)=>v }, ReduceMotion={ System:true };
export const withTiming = (to:number,options:{duration:number}) => ({to,duration:options.duration});
export const cancelAnimation = (ref:{frame:number}) => cancelAnimationFrame(ref.frame);
export function useSharedValue(initial:number) {
  const [,draw] = useReducer(n=>n+1,0);
  return useMemo(()=>({
    frame:0, value:initial,
    set(next:number|ReturnType<typeof withTiming>) {
      cancelAnimation(this);
      if (typeof next === 'number') {this.value=next; draw(); return;}
      const start=performance.now(), from=this.value;
      const duration=matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : next.duration;
      const tick=(now:number)=>{
        const t=duration>0 ? Math.max(0,Math.min(1,(now-start)/duration)) : 1;
        this.value=from+(next.to-from)*t;
        draw();
        if(t<1) this.frame=requestAnimationFrame(tick);
      };
      tick(start);
    }
  }),[initial]);
}
export const useAnimatedProps = (fn:()=>unknown) => fn();
export default {createAnimatedComponent:(Element:React.ElementType) =>
  ({animatedProps,...props}:any)=><Element {...props} {...animatedProps}/>};
