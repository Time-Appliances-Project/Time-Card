// Domain 42 two-step peer for the direct TimeStick Ethernet cable.
// Protocol timestamps on the PC are software observations.
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
#include <thread>

using Mono = std::chrono::steady_clock;
#include "ptp-wire.hpp"
static constexpr char group[] = "224.0.1.129";
static constexpr auto period = std::chrono::milliseconds(250);
struct Adapter { ULONG index; std::string name, ip; Identity identity; std::string guid; bool up, gateway; };
void check(bool ok, const char* action) {
    if (!ok) throw std::runtime_error(std::string(action) + " (Winsock " + std::to_string(WSAGetLastError()) + ")");
}
std::string utf8(const wchar_t* s) {
    auto size = WideCharToMultiByte(CP_UTF8,0,s,-1,nullptr,0,nullptr,nullptr);
    if (!size) return {};
    std::string out(size,'\0'); WideCharToMultiByte(CP_UTF8,0,s,-1,out.data(),size,nullptr,nullptr);
    out.pop_back(); return out;
}
std::vector<Adapter> adapters() {
    ULONG size = 16384, rc; std::vector<unsigned char> storage;
    do {
        storage.resize(size);
        rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER | GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_INCLUDE_ALL_INTERFACES,
            nullptr, reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data()), &size);
    } while (rc == ERROR_BUFFER_OVERFLOW);
    if (rc != NO_ERROR) throw std::runtime_error("Windows Ethernet enumeration failed: " + std::to_string(rc));
    std::vector<Adapter> list;
    for (auto p = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data()); p; p = p->Next) {
        if (p->IfType != IF_TYPE_ETHERNET_CSMACD ||
            p->PhysicalAddressLength != 6 || (p->Flags & IP_ADAPTER_NO_MULTICAST)) continue;
        MIB_IF_ROW2 row{};
        row.InterfaceLuid=p->Luid;
        if (GetIfEntry2(&row)!=NO_ERROR || row.InterfaceAndOperStatusFlags.FilterInterface ||
            !row.InterfaceAndOperStatusFlags.HardwareInterface) continue;
        auto mac=p->PhysicalAddress;
        Identity id{mac[0],mac[1],mac[2],255,254,mac[3],mac[4],mac[5],0,1};
        Adapter nic{p->IfIndex,utf8(p->FriendlyName),"",id,p->AdapterName,p->OperStatus==IfOperStatusUp,false};
        for (auto gateway=p->FirstGatewayAddress;gateway;gateway=gateway->Next) {
            if(gateway->Address.lpSockaddr && gateway->Address.lpSockaddr->sa_family==AF_INET &&
               reinterpret_cast<sockaddr_in*>(gateway->Address.lpSockaddr)->sin_addr.s_addr!=INADDR_ANY) nic.gateway=true;
        }
        for (auto a=p->FirstUnicastAddress; a; a=a->Next) {
            if (a->DadState != IpDadStatePreferred || a->Address.lpSockaddr->sa_family != AF_INET) continue;
            char ip[INET_ADDRSTRLEN]{}; auto addr=reinterpret_cast<sockaddr_in*>(a->Address.lpSockaddr)->sin_addr;
            if (inet_ntop(AF_INET,&addr,ip,sizeof(ip))) { nic.ip=ip; break; }
        }
        std::replace_if(nic.name.begin(),nic.name.end(),[](char c){return c=='\t' || c=='\r' || c=='\n';},' ');
        list.push_back(nic);
    }
    return list;
}
sockaddr_in address(const char* ip, unsigned port) {
    sockaddr_in addr{}; addr.sin_family=AF_INET; addr.sin_port=htons(port);
    check(inet_pton(AF_INET,ip,&addr.sin_addr)==1,"IPv4 address"); return addr;
}
struct Channel {
    SOCKET fd;
    Channel(const Adapter& nic, unsigned port) : fd(socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)) {
        check(fd!=INVALID_SOCKET,"Create UDP socket");
        try {
            auto set=[&](int level,int key,const auto& v) {
                check(setsockopt(fd,level,key,reinterpret_cast<const char*>(&v),sizeof(v))==0, "Set interface socket option");
            };
            const DWORD on=1, off=0; const auto ip=address(nic.ip.c_str(),port);
            set(SOL_SOCKET,SO_EXCLUSIVEADDRUSE,on);
            set(IPPROTO_IP,IP_IFLIST,on); set(IPPROTO_IP,IP_ADD_IFLIST,nic.index);
            set(IPPROTO_IP,IP_MULTICAST_IF,ip.sin_addr); set(IPPROTO_IP,IP_MULTICAST_TTL,on);
            set(IPPROTO_IP,IP_MULTICAST_LOOP,off);
            const auto any=address("0.0.0.0",port);
            check(bind(fd,reinterpret_cast<const sockaddr*>(&any),sizeof(any))==0,"Bind PTP port. Close any other PTP peer on this PC");
            ip_mreq membership{address(group,port).sin_addr,ip.sin_addr}; set(IPPROTO_IP,IP_ADD_MEMBERSHIP,membership);
        } catch (...) { closesocket(fd); throw; }
    }
    ~Channel(){ closesocket(fd); }
    Channel(const Channel&)=delete;
    void send(const Bytes& b, unsigned port) const {
        auto dest=address(group,port);
        check(sendto(fd,reinterpret_cast<const char*>(b.data()),static_cast<int>(b.size()),0,
            reinterpret_cast<const sockaddr*>(&dest),sizeof(dest))==static_cast<int>(b.size()),"Send PTP message");
    }
};
struct Exchange {
    const Adapter& nic; bool pc_master; Channel event, general;
    Mono::time_point origin=Mono::now();
    uint64_t wall=std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
    uint16_t sequence=0, pending=0; bool sync_seen=false, requested=false, bound=false;
    Identity peer{}; uint32_t peer_ip=0; unsigned sent=0, requests=0, responses=0;
    Mono::time_point pending_time{};
    uint64_t stamp() const { return wall+std::chrono::duration_cast<std::chrono::nanoseconds>(Mono::now()-origin).count(); }
    Exchange(const Adapter& n,bool master):nic(n),pc_master(master),event(n,319),general(n,320) {}
    void sync() {
        auto sync=packet(0,++sequence,nic.identity); auto t1=stamp(); event.send(sync,319);
        general.send(packet(8,sequence,nic.identity,t1),320); ++sent;
    }
    void receive(const Channel& c,unsigned port) {
        std::array<unsigned char,2048> raw{}; sockaddr_in from{}; int len=sizeof(from);
        int n=recvfrom(c.fd,reinterpret_cast<char*>(raw.data()),static_cast<int>(raw.size()),0,reinterpret_cast<sockaddr*>(&from),&len);
        auto arrival=stamp(); if(n==SOCKET_ERROR && WSAGetLastError()==WSAEMSGSIZE)return; check(n>=0,"Receive PTP message");
        Bytes b(raw.begin(),raw.begin()+n);
        if(ntohs(from.sin_port)!=port || !valid(b,port,nic.identity)) return;
        auto expected=address(pc_master?"169.254.1.199":"169.254.2.1",port);
        if(from.sin_addr.s_addr!=expected.sin_addr.s_addr)return;
        Identity identity{}; std::copy_n(b.begin()+20,10,identity.begin());
        auto seq=static_cast<uint16_t>(get(b,30,2)); unsigned kind=b[0];
        if(pc_master && (get(b,8,8)!=0 || get(b,34,6)!=0 || get(b,40,4)!=0))return;
        if((pc_master && kind!=1) || (!pc_master && kind==1)) return;
        if(!bound) { if(!pc_master && kind!=0)return; peer=identity; peer_ip=from.sin_addr.s_addr; bound=true; }
        if(peer!=identity || peer_ip!=from.sin_addr.s_addr)return;
        if(pc_master) {
            auto response=packet(9,seq,nic.identity,arrival);
            std::copy(peer.begin(),peer.end(),response.begin()+44); general.send(response,320); ++requests; ++responses;
        } else if(kind==0) {
            pending=seq; sync_seen=true; requested=false; pending_time=Mono::now(); ++sent;
        } else if(kind==8 && sync_seen && pending==seq && Mono::now()-pending_time < std::chrono::seconds(1)) {
            sync_seen=false; event.send(packet(1,++sequence,nic.identity),319); ++requests; requested=true;
        } else if(kind==9 && requested && sequence==seq && Mono::now()-pending_time < std::chrono::seconds(1) &&
            std::equal(nic.identity.begin(),nic.identity.end(),b.begin()+44)) { ++responses; requested=false; }
    }
    bool run() {
        auto next=Mono::now(), end=next+std::chrono::seconds(60);
        while(Mono::now()<end) {
            if(pc_master && Mono::now()>=next) {sync();next=Mono::now()+period;}
            fd_set fds; FD_ZERO(&fds); FD_SET(event.fd,&fds); FD_SET(general.fd,&fds);
            timeval timeout{0,10000}; check(select(0,&fds,nullptr,nullptr,&timeout)>=0,"Wait for PTP traffic");
            if(FD_ISSET(event.fd,&fds))receive(event,319);
            if(FD_ISSET(general.fd,&fds))receive(general,320);
        }
        std::cout<<"Sync messages: "<<sent<<", Delay_Req: "<<requests<<", Delay_Resp: "<<responses
                 <<"\nWindows peer timestamps: software. Compare with the USB run export.\n";
        return responses>0;
    }
};
int main(int argc, char** argv) {
    if(argc==2 && std::string(argv[1])=="--self-test") {
        if (!peer_protocol_test()) return 1;
        std::cout<<"Domain 42 packet checks passed.\n"; return 0;
    }
    WSADATA w{}; if(WSAStartup(MAKEWORD(2,2),&w))return 1;
    int rc=1;
    try {
        const auto list=adapters();
        if (argc==2 && std::string(argv[1])=="--list") {
            for (const auto& n:list)
                std::cout<<n.index<<'\t'<<n.guid<<'\t'<<n.up<<'\t'<<n.gateway<<'\t'<<n.ip<<'\t'<<n.name<<'\n';
            WSACleanup(); return 0;
        }
        std::string selected,role;
        if (argc==5 && std::string(argv[1])=="--adapter" && std::string(argv[3])=="--stick-role") {
            selected=argv[2]; role=argv[4];
        } else if (argc==1) {
            std::cout<<"Select the dedicated Ethernet port cabled directly to the TimeStick.\n";
            for (size_t i=0;i<list.size();++i) {
                const auto& n=list[i];
                std::cout<<i+1<<". "<<n.name<<"  "<<(n.up?n.ip:"link down")<<"  (ifIndex "<<n.index<<")"
                         <<(n.gateway?"  has gateway":"")<<"\n";
            }
            size_t n=0; std::cout<<"Cable port number: ";
            if (!(std::cin>>n)||n<1||n>list.size()) throw std::runtime_error("Invalid port selection.");
            selected=list[n-1].guid;
            int choice=0; std::cout<<"TimeStick role in ISPCS (1 = follower, 2 = grandmaster): ";
            if (!(std::cin>>choice) || (choice!=1 && choice!=2)) throw std::runtime_error("Invalid role.");
            role=choice==1?"follower":"grandmaster";
        } else throw std::runtime_error("Usage: TimeStick-Ethernet-Peer [--list | --adapter GUID --stick-role follower|grandmaster]");
        if (role!="follower" && role!="grandmaster") throw std::runtime_error("Invalid stick role.");
        const auto deadline=Mono::now()+std::chrono::seconds(45);
        for (;;) {
            const auto current=adapters();
            const auto nic=std::find_if(current.begin(),current.end(),[&](const Adapter& n){return n.guid==selected;});
            if (nic==current.end()) throw std::runtime_error("Selected Ethernet adapter is no longer present.");
            if (nic->gateway) throw std::runtime_error("Select a dedicated cable port without a default gateway.");
            if (nic->up && !nic->ip.empty()) {
                std::cout<<"Starting 60-second peer on "<<nic->name<<" ("<<nic->ip<<"), domain 42."<<std::endl;
                rc=Exchange(*nic,role=="follower").run()?0:2;
                break;
            }
            if (Mono::now()>=deadline) throw std::runtime_error("No active IPv4 link on the selected cable port. Start PTP on the TimeStick and check the cable.");
            std::this_thread::sleep_for(std::chrono::milliseconds(250));
        }
    } catch(const std::exception& e){std::cerr<<e.what()<<"\n";}
    WSACleanup();return rc;
}
