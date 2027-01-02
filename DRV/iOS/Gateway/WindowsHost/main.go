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
	artInstruments bool
	report         func(string, []byte)
	clients        map[netip.Addr]bool
	authorization  string
	read           func(context.Context, string) ([]byte, error)
	atomic         func(context.Context) ([]byte, error)
	lastAtomic     time.Time
	lastView       string
	mu             sync.Mutex
	last           time.Time
	cached         []byte
}

func (e *endpoint) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	peer, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil || !e.clients[peer.Addr().Unmap()] || r.TLS == nil {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	atomic := r.Method == "POST" && r.RequestURI == "/v1/sa53" && e.atomic != nil
	view := r.Header.Get("X-TimeCard-View")
	if (!atomic && (r.Method != "GET" || r.RequestURI != "/v1/snapshot")) || r.ContentLength != 0 ||
		len(r.Header.Values("X-TimeCard-View")) > 1 || (view != "" && (atomic || !validView(view, e.artInstruments))) {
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
	defer e.mu.Unlock()
	var body []byte
	if atomic {
		if time.Since(e.lastAtomic) < 10*time.Second {
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		e.lastAtomic = time.Now()
		data, err := e.atomic(r.Context())
		if err == nil {
			body = data
		}
	} else if view != e.lastView || time.Since(e.last) >= time.Second {
		data, err := e.read(r.Context(), view)
		if err != nil {
			data = nil
		}
		e.cached, e.last, e.lastView = data, time.Now(), view
		body = data
	} else {
		body = e.cached
	}
	if len(body) == 0 {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if n, err := w.Write(body); e.report != nil && err == nil && n == len(body) {
		if atomic {
			view = "sa53"
		}
		e.report(view, body)
	}
}

// Secondary requests select a fixed role, never a caller-provided service ID.
var artViews = map[string]string{"art": "", "art-sky": "sky", "art-sensors": "sensors", "art-mro50": "mro50"}

func validView(view string, enabled bool) bool {
	_, secondary := artViews[view]
	return workspaces[view] != "" || enabled && secondary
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
	checkView := flag.String("check-view", "", "with -check: sky, sensors, mro50, or sa53 (requires -sa53); print one private JSON report")
	art := flag.String("art-service", "", "optional fixed secondary ART service for read-only mRO-50 FPGA telemetry")
	instruments := flag.Bool("art-instruments", false, "also enable art, art-sky, art-sensors and art-mro50 on the fixed secondary ART")
	observe := flag.Int64("observe-until", 0, "temporary local response counts until Unix seconds (max 20 minutes)")
	atomic := flag.Bool("sa53", false, "allow an explicit SA5x status query on UART 2 at 57600 baud")
	allowed := clients{}
	flag.Var(allowed, "client", "allowed phone IPv4 address (repeatable)")
	flag.Parse()
	n, err := strconv.ParseUint(*service, 10, 64)
	if err != nil || strconv.FormatUint(n, 10) != *service || flag.NArg() != 0 || (*initPair && *check) {
		return errors.New("specify a numeric -service and a single operation")
	}
	if *art != "" {
		id, parseErr := strconv.ParseUint(*art, 10, 64)
		if parseErr != nil || strconv.FormatUint(id, 10) != *art || *art == *service || *initPair {
			return errors.New("specify a distinct numeric -art-service on the host or during a check")
		}
	}
	if *instruments && *art == "" {
		return errors.New("-art-instruments requires a fixed -art-service")
	}
	read := func(ctx context.Context, view string) ([]byte, error) {
		return snapshot(ctx, *service, view, *atomic, *art, *instruments)
	}
	if *checkView != "" {
		if !*check || (*checkView != "sa53" && !validView(*checkView, *instruments)) || (*checkView == "sa53" && !*atomic) {
			return errors.New("use -check with a valid view and -sa53 for an explicit oscillator read")
		}
		var data []byte
		if *checkView == "sa53" {
			data, err = readAtomic(context.Background(), *service)
		} else {
			data, err = read(context.Background(), *checkView)
		}
		if err != nil {
			return err
		}
		fmt.Println(string(data))
		return nil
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
	handler := &endpoint{clients: allowed, authorization: "Bearer " + token, read: read, artInstruments: *instruments}
	if *atomic {
		handler.atomic = func(ctx context.Context) ([]byte, error) { return readAtomic(ctx, *service) }
	}
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	if until := time.Unix(*observe, 0); until.After(time.Now()) {
		if time.Until(until) > 20*time.Minute {
			return errors.New("observation window exceeds 20 minutes")
		}
		handler.report = observeViews(ctx, until)
	}
	srv := &http.Server{
		Addr: net.JoinHostPort(ip.String(), "9462"), Handler: handler,
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 5 * time.Second, WriteTimeout: 24 * time.Second,
		IdleTimeout: 15 * time.Second, MaxHeaderBytes: 8192, ErrorLog: log.New(io.Discard, "", 0),
	}
	listener, err := net.Listen("tcp4", srv.Addr)
	if err != nil {
		return err
	}
	defer listener.Close()
	go announce(ctx, ip, allowed)
	return srv.ServeTLS(listener, "", "")
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
