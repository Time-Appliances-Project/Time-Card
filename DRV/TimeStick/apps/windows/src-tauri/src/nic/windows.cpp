// Windows TimeNIC, two-step IEEE 1588 UDPv4 E2E. NIC timestamps feed a
// continuous application clock. There is no generic NIC adjustment or PPS API.
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <mswsock.h>
#include <mstcpip.h>
#include <iphlpapi.h>
#include <windows.h>
#include "../../../bench/ptp-wire.hpp"
#include <chrono>
#include <cmath>
#include <cstring>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <tuple>

namespace {
using Mono = std::chrono::steady_clock;
using namespace std::chrono_literals;
struct Caps {
    uint64_t rate;
    BYTE cross, hardware[11], software[3];
    bool usable() const {
        return rate && cross && (hardware[0] || hardware[1] || hardware[8]) &&
            (hardware[2] || hardware[3] || hardware[9] || hardware[10]);
    }
};
struct Cross { uint64_t before, hardware, after; };
using Query = ULONG (WINAPI *)(const NET_LUID*, Caps*);
using Capture = ULONG (WINAPI *)(const NET_LUID*, Cross*);
template<typename Signature>
Signature lookup(HMODULE module, const char* name) {
    const auto address = module ? GetProcAddress(module,name) : nullptr;
    Signature function = nullptr;
    static_assert(sizeof(function)==sizeof(address));
    std::memcpy(&function, &address, sizeof(address));
    return function;
}
struct APIs {
    HMODULE module = GetModuleHandleW(L"iphlpapi.dll");
    Query active = lookup<Query>(module, "GetInterfaceActiveTimestampCapabilities");
    Query supported = lookup<Query>(module, "GetInterfaceSupportedTimestampCapabilities");
    Capture capture = lookup<Capture>(module, "CaptureInterfaceHardwareCrossTimestamp");
};
const APIs api;

struct Adapter {
    NET_LUID uid{};
    uint32_t index = 0, ip = 0;
    std::string label;
    bool up = false, supported = false, active = false;
    uint64_t rate = 0;
    Identity identity{};
};

std::string utf8(const wchar_t* text) {
    if (!text) return {};
    const int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (size <= 1) return {};
    std::string value(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, -1, value.data(), size, nullptr, nullptr);
    value.pop_back();
    return value;
}

std::vector<Adapter> adapters() {
    ULONG size = 16384;
    Bytes data(size);
    auto list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(data.data());
    ULONG rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_DNS_SERVER,
        nullptr, list, &size);
    if (rc == ERROR_BUFFER_OVERFLOW) {
        data.resize(size);
        list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(data.data());
        rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_DNS_SERVER,
            nullptr, list, &size);
    }
    if (rc != NO_ERROR) throw std::runtime_error("Could not enumerate Windows network adapters.");
    std::vector<Adapter> result;
    for (auto a = list; a; a = a->Next) {
        if (a->IfType != IF_TYPE_ETHERNET_CSMACD || a->PhysicalAddressLength != 6) continue;
        Adapter item;
        item.uid = a->Luid;
        item.index = a->IfIndex;
        item.label = utf8(a->FriendlyName);
        item.up = a->OperStatus == IfOperStatusUp;
        for (auto ip = a->FirstUnicastAddress; ip; ip = ip->Next) {
            if (!ip->Address.lpSockaddr || ip->Address.lpSockaddr->sa_family != AF_INET ||
                ip->DadState != IpDadStatePreferred) continue;
            item.ip = reinterpret_cast<sockaddr_in*>(ip->Address.lpSockaddr)->sin_addr.s_addr;
            break;
        }
        const auto* m = a->PhysicalAddress;
        item.identity = {m[0],m[1],m[2],0xff,0xfe,m[3],m[4],m[5],0,1};
        Caps caps{};
        item.supported = api.supported && !api.supported(&item.uid, &caps) && caps.usable();
        caps = {};
        item.active = api.active && api.capture && !api.active(&item.uid, &caps) && caps.usable();
        item.rate = caps.rate;
        result.push_back(item);
    }
    return result;
}

struct Socket {
    SOCKET value = INVALID_SOCKET;
    LPFN_WSARECVMSG receive = nullptr;
    LPFN_WSASENDMSG transmit = nullptr;
    ~Socket() { if (value != INVALID_SOCKET) closesocket(value); }
    void open(const Adapter& nic, uint16_t port) {
        value = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (value == INVALID_SOCKET) throw std::runtime_error("Could not open a PTP socket.");
        DWORD one = 1;
        if (setsockopt(value, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<char*>(&one), sizeof(one)))
            throw std::runtime_error("Could not reserve the PTP socket.");
        if (setsockopt(value, IPPROTO_IP, IP_PKTINFO, reinterpret_cast<char*>(&one), sizeof(one)))
            throw std::runtime_error("PTP ingress interface metadata is unavailable.");
        in_addr address{};
        address.s_addr = nic.ip;
        if (setsockopt(value, IPPROTO_IP, IP_MULTICAST_IF, reinterpret_cast<char*>(&address), sizeof(address)))
            throw std::runtime_error("Could not select the PTP multicast interface.");
        sockaddr_in local{};
        local.sin_family = AF_INET;
        local.sin_port = htons(port);
        if (bind(value, reinterpret_cast<sockaddr*>(&local), sizeof(local)))
            throw std::runtime_error("UDP port 319 or 320 is already in use.");
        ip_mreq membership{};
        InetPtonA(AF_INET, "224.0.1.129", &membership.imr_multiaddr);
        membership.imr_interface = address;
        if (setsockopt(value, IPPROTO_IP, IP_ADD_MEMBERSHIP,
            reinterpret_cast<char*>(&membership), sizeof(membership)))
            throw std::runtime_error("Could not join PTP multicast on the selected interface.");
        u_long nonblocking = 1;
        if (ioctlsocket(value, FIONBIO, &nonblocking))
            throw std::runtime_error("Could not configure the PTP socket.");
        DWORD count = 0;
        GUID recvGuid = WSAID_WSARECVMSG;
        GUID sendGuid = WSAID_WSASENDMSG;
        if (WSAIoctl(value, SIO_GET_EXTENSION_FUNCTION_POINTER, &recvGuid, sizeof(recvGuid), &receive,
                    sizeof(receive), &count, nullptr, nullptr) ||
            WSAIoctl(value, SIO_GET_EXTENSION_FUNCTION_POINTER, &sendGuid, sizeof(sendGuid), &transmit,
                    sizeof(transmit), &count, nullptr, nullptr))
            throw std::runtime_error("Windows PTP message APIs are unavailable.");
        if (port == 319) {
            TIMESTAMPING_CONFIG config{TIMESTAMPING_FLAG_RX | TIMESTAMPING_FLAG_TX, 16};
            if (WSAIoctl(value, SIO_TIMESTAMPING, &config, sizeof(config), nullptr, 0, &count, nullptr, nullptr))
                throw std::runtime_error("The driver refused packet timestamping.");
        }
    }
};

struct Message {
    Bytes data;
    Identity identity{};
    uint64_t raw = 0;
    uint16_t sequence = 0;
    uint8_t kind = 0;
    double correction() const {
        const auto bits = get(data, 8, 8);
        int64_t value;
        std::memcpy(&value, &bits, sizeof(value));
        return double(value) / 65536.0;
    }
    std::optional<int64_t> time() const {
        const auto seconds = get(data, 34, 6), ns = get(data, 40, 4);
        if (seconds >= INT64_MAX / 1000000000ULL || ns >= 1000000000) return {};
        return int64_t(seconds * 1000000000 + ns);
    }
};

struct Dataset {
    uint8_t priority = 128, clock_class = 248, accuracy = 0xfe, priority2 = 128;
    uint16_t variance = 0xffff, steps = 0;
    std::array<uint8_t, 8> gm{};
    auto key() const { return std::tie(priority, clock_class, accuracy, variance, priority2, gm, steps); }
};

struct Candidate {
    Dataset dataset;
    Mono::time_point expires;
    unsigned announces = 0;
    uint16_t sequence = 0;
};
struct Sync { uint16_t sequence; int64_t t2; Mono::time_point received; double correction; };
struct Exchange {
    uint16_t request; int64_t t1, t2, t3;
    double forward_correction;
    Mono::time_point sent;
};

struct Snapshot {
    uint64_t generation = 0, id = 0, sent = 0, responses = 0;
    int64_t offset = 0, delay = 0;
    double seconds = 0;
    uint32_t role = 0, fresh = 0;
};

struct Ptp {
    Adapter adapter;
    Socket event, general;
    unsigned domain, requested, tai;
    int64_t threshold;
    Dataset local;
    std::map<Identity,Candidate> candidates;
    std::optional<Identity> selected;
    std::optional<Sync> sync;
    std::optional<Exchange> exchange;
    Mono::time_point start = Mono::now(), next_announce = start, next_sync = start, next_delay = start,
        sample_time = start, next_link_check = start;
    uint64_t anchor_raw = 0;
    int64_t anchor_time = 0, frequency = 0;
    uint16_t announce_sequence = 0, sync_sequence = 0, delay_sequence = 0;
    uint32_t txid = 0;
    unsigned missing_tx = 0;
    bool first = true;
    Snapshot state{};

    Ptp(Adapter selected_adapter, unsigned requested_role, unsigned ptp_domain, unsigned utc_offset, int64_t step)
        : adapter(std::move(selected_adapter)), domain(ptp_domain), requested(requested_role),
          tai(utc_offset), threshold(step) {
        std::copy_n(adapter.identity.begin(), 8, local.gm.begin());
        event.open(adapter, 319);
        general.open(adapter, 320);
        FILETIME now{};
        GetSystemTimePreciseAsFileTime(&now);
        anchor_raw = raw_clock();
        const uint64_t ticks = uint64_t(now.dwHighDateTime) << 32 | now.dwLowDateTime;
        anchor_time = (ticks - 116444736000000000ULL) * 100 + tai * 1000000000LL;
    }

    uint64_t raw_clock() const {
        Cross sample{};
        if (!api.capture || api.capture(&adapter.uid, &sample) || !sample.hardware ||
            sample.after < sample.before)
            throw std::runtime_error("The NIC clock cross timestamp is unavailable.");
        return sample.hardware;
    }

    int64_t clock(uint64_t raw) const {
        const auto distance = raw >= anchor_raw
            ? static_cast<long double>(raw - anchor_raw) : -static_cast<long double>(anchor_raw - raw);
        const auto delta = distance * (1000000000.0L + frequency) / adapter.rate;
        // Also rejects timestamps from the OS/QPC clock or a reset NIC.
        if (std::abs(delta) > 86400.0L * 1e9L) throw std::runtime_error("NIC timestamp clock discontinuity.");
        return anchor_time + std::llround(delta);
    }

    void adjust(int64_t ppb, int64_t step = 0) {
        const auto raw = raw_clock();
        anchor_time = clock(raw) + step;
        anchor_raw = raw;
        frequency = ppb;
    }

    Bytes make(unsigned kind, uint16_t sequence, int64_t timestamp = 0) const {
        auto data = packet(kind, sequence, adapter.identity, timestamp);
        data[4] = static_cast<uint8_t>(domain);
        data[33] = kind == 1 ? 127 : 0;
        return data;
    }

    std::optional<uint64_t> send(Socket& socket, const Bytes& data, uint16_t port, bool stamp = false) {
        sockaddr_in peer{};
        peer.sin_family = AF_INET;
        peer.sin_port = htons(port);
        InetPtonA(AF_INET, "224.0.1.129", &peer.sin_addr);
        if (!stamp) {
            if (sendto(socket.value, reinterpret_cast<const char*>(data.data()), int(data.size()), 0,
                reinterpret_cast<sockaddr*>(&peer), sizeof(peer)) == SOCKET_ERROR)
                throw std::runtime_error("PTP multicast transmission failed.");
            return {};
        }
        WSABUF payload{ULONG(data.size()), reinterpret_cast<char*>(const_cast<unsigned char*>(data.data()))};
        alignas(WSACMSGHDR) char ancillary[WSA_CMSG_SPACE(sizeof(uint32_t))]{};
        WSAMSG msg{reinterpret_cast<sockaddr*>(&peer), sizeof(peer), &payload, 1,
            {ULONG(sizeof(ancillary)), ancillary}, 0};
        auto hdr = WSA_CMSG_FIRSTHDR(&msg);
        hdr->cmsg_len = WSA_CMSG_LEN(sizeof(uint32_t));
        hdr->cmsg_level = SOL_SOCKET;
        hdr->cmsg_type = SO_TIMESTAMP_ID;
        ++txid;
        std::memcpy(WSA_CMSG_DATA(hdr), &txid, sizeof(txid));
        DWORD count = 0;
        if (socket.transmit(socket.value, &msg, 0, &count, nullptr, nullptr))
            throw std::runtime_error("Windows refused timestamped transmission.");
        auto limit = Mono::now() + 50ms;
        while (Mono::now() < limit) {
            uint64_t value = 0;
            if (!WSAIoctl(socket.value, SIO_GET_TX_TIMESTAMP, &txid, sizeof(txid), &value, sizeof(value),
                       &count, nullptr, nullptr)) {
                if (count == sizeof(value) && value) return value;
                break;
            }
            if (WSAGetLastError() != WSAEWOULDBLOCK) break;
            Sleep(1);
        }
        return {};
    }

    bool receive(Socket& socket, uint16_t port, Message& out) {
        std::array<unsigned char, 2048> bytes{};
        alignas(WSACMSGHDR) char ancillary[256]{};
        WSABUF payload{ULONG(bytes.size()), reinterpret_cast<char*>(bytes.data())};
        WSAMSG msg{nullptr, 0, &payload, 1, {ULONG(sizeof(ancillary)), ancillary}, 0};
        DWORD size = 0;
        if (socket.receive(socket.value, &msg, &size, nullptr, nullptr)) return false;
        if ((msg.dwFlags & (MSG_TRUNC | MSG_CTRUNC)) || size < 34) return true;
        DWORD ifindex = 0;
        for (auto hdr = WSA_CMSG_FIRSTHDR(&msg); hdr; hdr = WSA_CMSG_NXTHDR(&msg,hdr)) {
            if (hdr->cmsg_level == SOL_SOCKET && hdr->cmsg_type == SO_TIMESTAMP &&
                hdr->cmsg_len >= WSA_CMSG_LEN(sizeof(out.raw)))
                std::memcpy(&out.raw, WSA_CMSG_DATA(hdr), sizeof(out.raw));
            if (hdr->cmsg_level == IPPROTO_IP && hdr->cmsg_type == IP_PKTINFO &&
                hdr->cmsg_len >= WSA_CMSG_LEN(sizeof(IN_PKTINFO))) {
                IN_PKTINFO info{};
                std::memcpy(&info, WSA_CMSG_DATA(hdr), sizeof(info));
                ifindex = info.ipi_ifindex;
            }
        }
        if (ifindex != adapter.index || bytes[4] != domain || (bytes[1] & 0x0f) != 2 ||
            (bytes[0] & 0xf0) || (bytes[6] & 4)) return true;
        const unsigned kind = bytes[0];
        unsigned minimum;
        switch (kind) {
            case 0: case 1: case 8: minimum = 44; break;
            case 9: minimum = 54; break;
            case 11: minimum = 64; break;
            default: return true;
        }
        const unsigned declared = (unsigned(bytes[2]) << 8) | bytes[3];
        if (declared < minimum || declared > size || port != (kind < 2 ? 319 : 320)) return true;
        std::copy_n(bytes.begin()+20, 10, out.identity.begin());
        if (out.identity == adapter.identity) return true;
        out.data.assign(bytes.begin(), bytes.begin()+declared);
        out.sequence = uint16_t(get(out.data, 30, 2));
        out.kind = static_cast<uint8_t>(kind);
        return true;
    }

    void elect(Mono::time_point now) {
        for (auto i = candidates.begin(); i != candidates.end(); )
            if (i->second.expires < now) i = candidates.erase(i); else ++i;
        std::optional<Identity> best;
        for (const auto& [id, candidate] : candidates) {
            if (candidate.announces < 2) continue;
            if (!best || candidate.dataset.key() < candidates.at(*best).dataset.key()) best = id;
        }
        unsigned next = 0;
        if (requested == 2) next = 2;
        else if (requested == 1) next = best ? 1 : 0;
        else if (best && candidates.at(*best).dataset.key() < local.key()) next = 1;
        else if (now - start >= 3s) next = 2;
        if (next != 1) best.reset();
        if (next == state.role && best == selected) return;
        selected = best;
        state.role = next;
        ++state.generation;
        state.fresh = 0;
        missing_tx = 0;
        first = true;
        sync.reset();
        exchange.reset();
        adjust(0);
    }

    void announce(Mono::time_point now) {
        if (now < next_announce) return;
        auto frame = make(11, announce_sequence++);
        frame.resize(64);
        put(frame, 2, 64, 2);
        frame[32] = 5;
        frame[7] = 0x08; // PTP timescale, no traceability claim
        put(frame, 44, tai, 2);
        frame[47] = local.priority;
        frame[48] = local.clock_class;
        frame[49] = local.accuracy;
        put(frame, 50, local.variance, 2);
        frame[52] = local.priority2;
        std::copy(local.gm.begin(), local.gm.end(), frame.begin()+53);
        frame[63] = 0xa0;
        send(general, frame, 320);
        next_announce = now + 1s;
    }

    void emit_sync(Mono::time_point now) {
        if (now < next_sync) return;
        const auto seq = sync_sequence++;
        if (auto stamp = send(event, make(0, seq), 319, true)) {
            send(general, make(8, seq, clock(*stamp)), 320);
            ++state.sent;
            missing_tx = 0;
        } else if (++missing_tx >= 3) {
            throw std::runtime_error("The driver did not return hardware Sync transmit timestamps.");
        }
        next_sync = now + 1s;
    }

    void consume(const Message& message, Mono::time_point now) {
        const auto& data = message.data;
        if (data.empty()) return;
        if (message.kind == 11) {
            if (get(data, 61, 2) >= 255 || data[48] == 255) return;
            if (candidates.size() >= 64 && !candidates.count(message.identity)) return;
            auto& candidate = candidates[message.identity];
            if (candidate.announces && candidate.sequence == message.sequence) return;
            candidate.sequence = message.sequence;
            candidate.dataset = {data[47], data[48], data[49], data[52],
                uint16_t(get(data, 50, 2)), uint16_t(get(data, 61, 2)), {}};
            std::copy_n(data.begin()+53, 8, candidate.dataset.gm.begin());
            const int interval = std::clamp(int(static_cast<int8_t>(data[33])), -3, 4);
            candidate.expires = now + std::chrono::milliseconds(std::llround(3000 * std::exp2(interval)));
            if (candidate.announces < 2) ++candidate.announces;
            return;
        }
        if (state.role == 2 && message.kind == 1 && message.raw) {
            auto reply = make(9, message.sequence, clock(message.raw));
            std::copy(message.identity.begin(), message.identity.end(), reply.begin()+44);
            std::copy_n(data.begin()+8, 8, reply.begin()+8);
            send(general, reply, 320);
            ++state.responses;
            return;
        }
        if (state.role != 1 || selected != message.identity) return;
        if (message.kind == 0 && message.raw && (data[6] & 2)) {
            sync = Sync{message.sequence, clock(message.raw), now, message.correction()};
        } else if (message.kind == 8 && sync && sync->sequence == message.sequence &&
                   now - sync->received < 2s && now >= next_delay) {
            const auto start_sync = *sync;
            sync.reset();
            const auto t1 = message.time();
            if (!t1) return;
            const auto seq = delay_sequence++;
            auto request = make(1, seq);
            const auto t3 = send(event, request, 319, true);
            next_delay = now + 1s;
            if (t3) {
                exchange = Exchange{seq, *t1, start_sync.t2, clock(*t3),
                    start_sync.correction + message.correction(), now};
                missing_tx = 0;
            } else if (++missing_tx >= 3) {
                throw std::runtime_error("The driver did not return hardware Delay_Req transmit timestamps.");
            }
        } else if (message.kind == 9 && exchange && exchange->request == message.sequence &&
                   now - exchange->sent < 2s &&
                   std::equal(adapter.identity.begin(), adapter.identity.end(), data.begin()+44)) {
            auto pair = *exchange;
            exchange.reset();
            const auto t4 = message.time();
            if (!t4) return;
            const double forward = double(pair.t2 - pair.t1) - pair.forward_correction;
            const double reverse = double(*t4 - pair.t3) - message.correction();
            const double delay = (forward + reverse) / 2;
            const double offset = (forward - reverse) / 2;
            if (std::abs(delay) > 1e9 || std::abs(offset) > 86400e9) return;
            if (first && threshold && std::abs(offset) > double(threshold)) {
                adjust(0, -std::llround(offset));
                first = false;
                sync.reset();
                return;
            }
            first = false;
            state.offset = std::llround(offset);
            state.delay = std::llround(delay);
            state.seconds = std::chrono::duration<double>(now-start).count();
            ++state.id;
            state.fresh = 1;
            sample_time = now;
            const int spacing = std::clamp(int(static_cast<int8_t>(data[33])), 0, 4);
            next_delay = now + std::chrono::milliseconds(1000 * (1 << spacing));
        }
    }

    void tick() {
        auto now=Mono::now();
        if (now >= next_link_check) {
            MIB_IF_ROW2 link{};
            link.InterfaceLuid = adapter.uid;
            Caps caps{};
            if (GetIfEntry2(&link) || link.OperStatus != IfOperStatusUp || !api.active ||
                api.active(&adapter.uid, &caps) || !caps.usable() || caps.rate != adapter.rate)
                throw std::runtime_error("The Ethernet link or its hardware timestamp configuration changed.");
            next_link_check = now + 1s;
        }
        elect(now);
        // Read event before general so a Sync generally precedes Follow_Up.
        for (unsigned i = 0; i < 32; ++i) {
            Message event_message, general_message;
            bool a = receive(event, 319, event_message);
            bool b = receive(general, 320, general_message);
            if (!a && !b) break;
            consume(event_message, now);
            consume(general_message, now);
        }
        if (state.role == 2) {
            emit_sync(now);
            if (state.sent) announce(now);
        }
        if (now - sample_time > 3s) state.fresh = 0;
    }
};

void error_text(const char* text, char* out, size_t length) {
    if (length) { std::strncpy(out,text,length-1); out[length-1]='\0'; }
}

bool winsock() {
    static const bool ok = [] { WSADATA data{}; return WSAStartup(MAKEWORD(2,2),&data) == 0; }();
    return ok;
}
}

extern "C" {
typedef void (*AdapterCallback)(void*, uint64_t, const char*, int, int, int, int);
int timenic_windows_adapters(void* context, AdapterCallback callback, char* error, size_t length) {
    try {
        for (const auto& row : adapters())
            callback(context, row.uid.Value, row.label.c_str(), row.up, row.ip != 0, row.supported, row.active);
        return 0;
    } catch (const std::exception& e) { error_text(e.what(),error,length); return -1; }
}

void* timenic_windows_start(uint64_t luid, unsigned role, unsigned domain, unsigned tai, int64_t step,
                           char* error, size_t length) {
    try {
        if (!winsock()) throw std::runtime_error("Winsock is unavailable.");
        auto rows = adapters();
        auto row = std::find_if(rows.begin(),rows.end(),[luid](const Adapter& a) {return a.uid.Value == luid;});
        if (row == rows.end() || !row->up || !row->ip || !row->active)
            throw std::runtime_error("The selected adapter has no active hardware timestamping or IPv4 link.");
        return new Ptp(*row,role,domain,tai,step);
    } catch (const std::exception& e) { error_text(e.what(),error,length); return nullptr; }
}

int timenic_windows_tick(void* handle, Snapshot* out, char* error, size_t length) {
    try {
        auto& run = *static_cast<Ptp*>(handle);
        run.tick();
        *out = run.state;
        return 0;
    } catch (const std::exception& e) { error_text(e.what(),error,length); return -1; }
}

int timenic_windows_correct(void* handle, uint64_t id, int64_t ppb, char* error, size_t length) {
    try {
        auto& run = *static_cast<Ptp*>(handle);
        if (run.state.role != 1 || !run.state.fresh || run.state.id != id)
            throw std::runtime_error("The PTP measurement expired before correction.");
        run.adjust(ppb);
        return 0;
    } catch (const std::exception& e) { error_text(e.what(),error,length); return -1; }
}

void timenic_windows_close(void* handle) { delete static_cast<Ptp*>(handle); }
}
