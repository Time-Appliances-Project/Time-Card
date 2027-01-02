#pragma once
#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>
using Bytes = std::vector<unsigned char>;
using Identity = std::array<unsigned char,10>;
inline void put(Bytes& b,size_t at,uint64_t value,unsigned count) {
    while(count) { b[at+--count]=static_cast<unsigned char>(value); value>>=8; }
}
inline uint64_t get(const Bytes& b,size_t at,unsigned count) {
    uint64_t v=0; while(count--) v=(v<<8)|b[at++]; return v;
}
inline int control(unsigned kind) {return kind==8 ? 2 : kind==9 ? 3 : static_cast<int>(kind);}
inline Bytes packet(unsigned kind,uint16_t seq,const Identity& source,uint64_t stamp=0) {
    Bytes b(kind==9?54:44);
    b[0]=kind; b[1]=2; b[3]=static_cast<unsigned char>(b.size()); b[4]=42; b[6]=kind==0?2:0;
    std::copy(source.begin(),source.end(),b.begin()+20); put(b,30,seq,2); b[32]=control(kind); b[33]=127;
    put(b,34,stamp/1000000000,6); put(b,40,stamp%1000000000,4); return b;
}
inline bool valid(const Bytes& b,unsigned port,const Identity& own) {
    if (b.size()!=44 && b.size()!=54) return false;
    unsigned kind=b[0];
    if (kind!=0 && kind!=1 && kind!=8 && kind!=9) return false;
    return b.size()==(kind==9?54u:44u) && b[1]==2 && get(b,2,2)==b.size() && b[4]==42 && b[5]==0 &&
        b[6]==(kind==0?2:0) && b[7]==0 && port==(kind<2?319u:320u) && get(b,16,4)==0 &&
        b[32]==control(kind) && b[33]==127 && get(b,40,4)<1000000000 &&
        get(b,20,8)!=0 && get(b,20,8)!=UINT64_MAX && get(b,28,2)>0 && get(b,28,2)<65535 &&
        !std::equal(own.begin(),own.end(),b.begin()+20);
}
inline bool peer_protocol_test() {
    Identity nic{2,0,0,255,254,0,0,1,0,1}, stick{0xcc,0x47,0x92,255,254,0,2,3,0,1};
    for (const auto kind : {0,1,8,9}) {
        unsigned port = kind < 2 ? 319 : 320;
        const uint64_t sample = kind < 2 ? 0 : 1735689600123456789ULL;
        auto b=packet(kind,65535,stick,sample);
        if (!valid(b,port,nic) || valid(b,port,stick) || valid(b,port==319?320:319,nic) ||
            get(b,30,2)!=65535 || get(b,34,6)*1000000000+get(b,40,4)!=sample) return false;
        b[4]=0; if (valid(b,port,nic)) return false;
    }
    return true;
}
