// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"context"
	"net"
	"net/netip"
	"time"
)

// A hint only. No credentials, certificate, service ID, or sensor data.
// Routers may rewrite the packet source. The phone compares the bind address
// with a separately trusted pairing. Never broadcast or accept UDP requests.
func discoveryHint(ip net.IP) []byte {
	return []byte("TimeCardStudio/1 " + ip.String())
}

func announce(ctx context.Context, ip net.IP, allowed clients) {
	ticker := time.NewTicker(3 * time.Second)
	defer ticker.Stop()
	for {
		for peer, enabled := range allowed {
			if !enabled || !peer.Is4() || !peer.IsPrivate() {
				continue
			}
			addr := net.UDPAddrFromAddrPort(netip.AddrPortFrom(peer, 9463))
			conn, err := net.DialUDP("udp4", &net.UDPAddr{IP: ip}, addr)
			if err == nil {
				conn.SetWriteDeadline(time.Now().Add(time.Second))
				conn.Write(discoveryHint(ip))
				conn.Close()
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
