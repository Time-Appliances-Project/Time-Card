#ifndef TS_APPLE_PTM_CORRELATION_H
#define TS_APPLE_PTM_CORRELATION_H
#include <stdint.h>
#include <stddef.h>
#include <math.h>
// Keep a conservative controller allowance in addition to the measured edge bracket.
#define TS_APPLE_USB_FRAME_UNCERTAINTY_NS 200000u
#define TS_APPLE_USB_EDGE_MAX_NS 100000u
typedef struct { uint64_t frame, before, after; } ts_apple_frame_read;
/* A counter transition lies between the preceding read's start and the next
 * read's end. Never interpret the API's retrieval timestamp as a frame edge.
 * Return 1 while the counter has not advanced, 2 for an invalid/gapped edge. */
static int ts_apple_frame_edge(ts_apple_frame_read previous,ts_apple_frame_read current,
 long double ns_per_tick,uint64_t *reference,uint32_t *bracket_ns){
 if(!reference||!bracket_ns||!isfinite(ns_per_tick)||ns_per_tick<=0||
    previous.before>previous.after||previous.after>current.before||current.before>current.after||
    current.frame<previous.frame)return 2;
 if(current.frame==previous.frame)return 1;
 if(previous.frame==UINT64_MAX||current.frame-previous.frame!=1)return 2;
 long double width=(current.after-previous.before)*ns_per_tick;
 if(width<=0||width>TS_APPLE_USB_EDGE_MAX_NS)return 2;
 *reference=previous.before+(current.after-previous.before)/2;
 *bracket_ns=(uint32_t)ceill(width);return 0;
}
/* Correlate public USB microframe timestamps with the device capture. Callers
 * must include the observed request envelope in clock uncertainty. Fit residuals
 * do not establish absolute accuracy of the controller's reference timestamp. */
typedef struct {
 uint64_t seconds;
 uint32_t nanoseconds, generation, sequence, capture_window_ns;
 int64_t host_delta_ns;
 long double estimated_host_ticks;
} ts_apple_ptm_pair;
static uint32_t ts_u32(const uint8_t *p){return (uint32_t)p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24;}
static int ts_apple_ptm_pair_decode(const uint8_t *raw,size_t size,uint64_t frame,
 uint64_t reference_ticks,uint64_t before_ticks,uint64_t after_ticks,
 long double ns_per_tick,ts_apple_ptm_pair *result){
 if(!raw||!result||size!=80||!isfinite(ns_per_tick)||ns_per_tick<=0||
    after_ticks<before_ticks||reference_ticks>after_ticks)return 1;
 if((after_ticks-before_ticks)*ns_per_tick>100000000.L||
    (after_ticks-reference_ticks)*ns_per_tick>250000000.L)return 2;
 uint32_t w[20];for(unsigned i=0;i<20;i++)w[i]=ts_u32(raw+i*4);
 if(w[0]!=0x31425054u||w[1]!=(1u|(80u<<16))||w[2]||w[3]!=15||!w[5])return 3;
 if((w[7]&7)!=7||!w[8]||!w[9]||w[9]>32||(w[12]>>16)||(w[16]>>16)||
    w[10]>=1000000000||w[14]>=1000000000)return 4;
 if((w[17]&0x1000003)!=0x1000000||(w[18]&0x1000003)!=0x1000000||!w[19]||w[19]>512)return 5;
 if(w[13]>>27||(w[13]&8191)>=7500)return 6;
 uint64_t a=(uint64_t)w[11]|(uint64_t)w[12]<<32,b=(uint64_t)w[15]|(uint64_t)w[16]<<32;
 if(b<a||b-a>1)return 7;
 int64_t window=(int64_t)(b-a)*1000000000+(int64_t)w[14]-w[10];
 if(window<=0||window>5000)return 7;
 /* Use integer third-nanoseconds: the device fraction is a 60 MHz count.
  * Both counters wrap every 16384 microframes (2.048 seconds). */
 const int64_t period=6144000000LL;
 int64_t device3=(int64_t)((w[13]>>13)&16383)*375000+(w[13]&8191)*50;
 int64_t host3=(int64_t)(frame&16383)*375000,delta3=device3-host3;
 if(delta3>period/2)delta3-=period;if(delta3< -period/2)delta3+=period;
 long double estimate=(long double)reference_ticks+(long double)delta3/(3*ns_per_tick);
 /* This coherence filter is not an accuracy bound. It only rejects a counter
  * domain/epoch mismatch or a capture outside its request interval. */
 const long double tolerance_ticks=250000.L/ns_per_tick;
 if(estimate+tolerance_ticks<before_ticks||estimate-tolerance_ticks>after_ticks)return 8;
 uint64_t middle=(uint64_t)w[10]+(uint64_t)window/2;
 ts_apple_ptm_pair value={a+middle/1000000000,(uint32_t)(middle%1000000000),w[4],w[5],(uint32_t)window,(int64_t)llroundl((long double)delta3/3),estimate};
 if(value.seconds>0xffffffffffffULL)return 9;
 *result=value;return 0;
}
static int ts_apple_ptm_frame_pair_decode(const uint8_t *raw,size_t size,uint64_t frame,
 uint64_t reference_ticks,uint64_t before_ticks,uint64_t after_ticks,
 long double ns_per_tick,ts_apple_ptm_pair *result){
 if(!reference_ticks||frame>UINT64_MAX/8)return 1;
 return ts_apple_ptm_pair_decode(raw,size,frame*8,reference_ticks,before_ticks,after_ticks,ns_per_tick,result);
}
#endif
