// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"context"
	"crypto/subtle"
	"crypto/tls"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"sync"
	"time"
)

type endpoint struct {
	clients       map[netip.Addr]bool
	authorization string
	read          func(context.Context) ([]byte, error)
	mu            sync.Mutex
	last          time.Time
	cached        []byte
}

func (e *endpoint) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	peer, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil || !e.clients[peer.Addr().Unmap()] || r.TLS == nil {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	if r.Method != "GET" || r.RequestURI != "/v1/snapshot" || r.ContentLength != 0 {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	values := r.Header.Values("Authorization")
	if len(values) != 1 || subtle.ConstantTimeCompare([]byte(values[0]), []byte(e.authorization)) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if !e.mu.TryLock() {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	if time.Since(e.last) >= time.Second {
		data, err := e.read(r.Context())
		if err != nil {
			data = nil
		}
		e.cached, e.last = data, time.Now()
	}
	body := e.cached
	e.mu.Unlock()
	if len(body) == 0 {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Write(body)
}

type clients map[netip.Addr]bool

func (c clients) Set(s string) error {
	a, err := netip.ParseAddr(s)
	if err != nil || !a.Is4() || !a.IsPrivate() {
		return errors.New("provide one private IPv4 address per -client")
	}
	c[a] = true
	return nil
}
func (c clients) String() string { return "" }

func run() error {
	addr := flag.String("bind", "", "private IPv4 address of the Windows card host")
	service := flag.String("service", "", "numeric Windows card service ID")
	initPair := flag.Bool("init", false, "create a new private pairing in the current directory, then exit")
	check := flag.Bool("check", false, "read the selected card once without starting a listener")
	allowed := clients{}
	flag.Var(allowed, "client", "allowed phone IPv4 address (repeatable)")
	flag.Parse()
	n, err := strconv.ParseUint(*service, 10, 64)
	if err != nil || strconv.FormatUint(n, 10) != *service || flag.NArg() != 0 || (*initPair && *check) {
		return errors.New("specify a numeric -service and a single operation")
	}
	if *check {
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		row, err := readCard(ctx, *service)
		if err != nil {
			return err
		}
		imu, ok := row["imu"].(map[string]any)
		if !ok {
			return errors.New("clock available, no valid motion report")
		}
		fmt.Printf("%s: %s motion available\n", row["name"], imu["chip"])
		return nil
	}
	ip := net.ParseIP(*addr).To4()
	if ip == nil || !ip.IsPrivate() {
		return errors.New("specify a private IPv4 -bind address")
	}
	if *initPair {
		return initialize(ip, *service)
	}
	if len(allowed) == 0 {
		return errors.New("specify the phone address with -client")
	}
	cert, token, err := credentials(ip, *service)
	if err != nil {
		return err
	}
	handler := &endpoint{clients: allowed, authorization: "Bearer " + token, read: func(ctx context.Context) ([]byte, error) {
		return snapshot(ctx, *service)
	}}
	srv := &http.Server{
		Addr: net.JoinHostPort(ip.String(), "9462"), Handler: handler,
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 5 * time.Second, WriteTimeout: 10 * time.Second,
		IdleTimeout: 15 * time.Second, MaxHeaderBytes: 8192, ErrorLog: log.New(io.Discard, "", 0),
	}
	listener, err := net.Listen("tcp4", srv.Addr)
	if err != nil {
		return err
	}
	defer listener.Close()
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	go announce(ctx, ip, allowed)
	return srv.ServeTLS(listener, "", "")
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
