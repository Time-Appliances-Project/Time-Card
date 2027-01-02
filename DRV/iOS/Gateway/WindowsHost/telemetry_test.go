// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
)

func TestWorkspace(t *testing.T) {
	decode := func(view, raw string) map[string]any {
		row := map[string]any{"profile": 4}
		addWorkspace(json.NewDecoder(strings.NewReader(raw)), row, "8", view)
		return row
	}
	const frame = `{"protocol":1,"ok":true,"data":{"service":"8","workspace":"gnss-sky","cap":{"BoardProfile":4},"sky":{"port":0,"epoch":560000,"satellites":[
        {"constellation":"Galileo","id":"9","elevation":60,"azimuth":120,"cn0":36,"used":true},
        {"constellation":"GPS","id":"3","elevation":-1,"azimuth":85,"cn0":23},
        {"constellation":"Galileo","id":"9","elevation":60,"azimuth":120,"cn0":36,"used":true}]}}}`
	row := decode("sky", frame)
	sats := row["satellites"].([]any)
	if row["skyEpoch"] != 560000 || len(sats) != 1 || sats[0].(map[string]any)["id"] != "GA9" || !*sats[0].(map[string]any)["used"].(*bool) {
		t.Fatal("bad NAV-SAT frame")
	}
	for _, bad := range []string{strings.Replace(frame, `"8"`, `"9"`, 1), strings.Replace(frame, `"port":0`, `"port":1`, 1), strings.Replace(frame, "560000", "604800000", 1), strings.Replace(frame, "gnss-sky", "leds", 1), strings.Replace(frame, `"BoardProfile":4`, `"BoardProfile":3`, 1)} {
		if decode("sky", bad)["satellites"] != nil {
			t.Fatal("unqualified sky frame")
		}
	}
	const board = `{"protocol":1,"ok":true,"data":{"service":"8","workspace":"leds","cap":{"BoardProfile":4},"Board sensors":{
        "Temperatures":[{"IsPresent":true,"IsValid":true,"TemperatureCelsius":42},{"IsPresent":false,"IsValid":true,"TemperatureCelsius":0}],
        "Humidity":{"IsPresent":true,"IsValid":true,"HasValidCrc":true,"HumidityPercent":0},
        "Pressure":{"IsPresent":true,"IsValid":true,"HasValidCrc":true,"HasCompensatedPressure":false,"PressureHectopascals":1001},
        "12 V":{"IsPresent":true,"IsValid":true,"IsConversionReady":true,"VoltageVolts":12.2},
        "5 V":{"IsPresent":true,"IsValid":true,"HasOverflow":true,"IsConversionReady":true,"VoltageVolts":5.2}}}}`
	values := decode("sensors", board)["sensors"].(map[string]float64)
	if humidity, ok := values["humidity"]; !ok || humidity != 0 || len(values) != 3 || values["v12"] != 12.2 || values["board1"] != 42 {
		t.Fatal("bad sensor validity", values)
	}
}

func TestARTStatus(t *testing.T) {
	first := strings.Replace(clockFrame, `"board_profile":4`, `"board_profile":2`, 1)
	status := first + `
	{"ok":true,"protocol":1,"data":{"service":"8","workspace":"atomic",
	"cap":{"BoardProfile":2,"HasDirectMro50":true,"OscillatorType":2},
	"Oscillator":{"IsPresent":true,"IsEnabled":true,"IsLocked":false,"IsFineValid":true,"FineAdjustment":0,
	"IsCoarseValid":false,"CoarseAdjustment":55,"TemperatureRaw":1711,"IsSerialRouteEnabled":false},
	"Phase":{"IsPresent":true,"IsEnabled":false,"IsPhaseValid":true,"PhaseNanoseconds":15.2}}}`
	row := decodeART([]byte(status), "8")
	if row == nil || *row["locked"].(*bool) || *row["fine"].(*uint32) != 0 || row["coarse"] != nil || row["phaseNS"] != nil {
		t.Fatal("invalid ART validity handling")
	}
	valid := strings.Replace(status, `"IsEnabled":false`, `"IsEnabled":true`, 1)
	if *decodeART([]byte(valid), "8")["phaseNS"].(*float64) != 15.2 {
		t.Fatal("paired phase missing")
	}
	for _, bad := range []string{strings.Replace(status, first, clockFrame, 1),
		strings.Replace(status, `"BoardProfile":2`, `"BoardProfile":4`, 1),
		strings.Replace(status, `"service":"8","workspace"`, `"service":"9","workspace"`, 1),
		strings.Replace(status, `"HasDirectMro50":true`, `"HasDirectMro50":false`, 1),
		strings.Replace(status, `"IsPresent":true`, `"IsPresent":false`, 1),
		strings.Replace(status, `"atomic"`, `"leds"`, 1)} {
		if decodeART([]byte(bad), "8") != nil {
			t.Fatal("wrong ART identity or workspace was accepted")
		}
	}
}

func TestFixedAtomicRead(t *testing.T) {
	start := strings.Replace(clockFrame, `"imu-read-v1"`, `"imu-read-v1","review-v1"`, 1)
	start = strings.Replace(start, `"connected":true`, `"connected":true,"actions":["sa53"],"control":true`, 1)
	frames := start + `
    {"ok":true,"protocol":1,"data":{"service":"8","workspace":"atomic","cap":{"BoardProfile":4,"HasAtomicUart":true},"UART 2":{"IsPresent":true},"Lease":{"IsActive":false}}}
    {"ok":true,"protocol":1,"data":{"review":{"service":"8","summary":"Query SA5x identity and telemetry on UART 2","token":"fixture"}}}
    {"ok":true,"protocol":1,"data":{"service":"8","page":"atomic","operation":"sa53","readback":{"Device":"sa5x","serial?":"private","Temperature":"58900","Locked":"1","PpsInDetected":"1","Phase":"13","JamSyncing":"0","Disciplining":"0","PhaseMetering":"0","issues":["invalid reply"]}}}`
	var input bytes.Buffer
	art := strings.Replace(frames, `"board_profile":4`, `"board_profile":2`, 1)
	if _, err := atomicQuery(&input, strings.NewReader(art), "8"); err == nil || strings.Count(input.String(), "\n") != 1 {
		t.Fatal("SA53 read should stop at inventory for ART")
	}
	input.Reset()
	data, err := atomicQuery(&input, strings.NewReader(frames), "8")
	if err != nil || !strings.Contains(string(data), `"Temperature":58900`) || strings.Contains(string(data), `"Phase":`) || strings.Contains(string(data), "private") || strings.Contains(string(data), "fixture") || strings.Count(input.String(), "\n") != 4 {
		t.Fatal("unexpected SA53 read", err)
	}
	for _, bad := range []string{strings.Replace(frames, "SA5x", "Other", 1), strings.Replace(frames, `"IsActive":false`, `"IsActive":true`, 1), strings.Replace(frames, `"UART 2"`, `"UART 0"`, 1)} {
		input.Reset()
		if _, err := atomicQuery(&input, strings.NewReader(bad), "8"); err == nil || strings.Contains(input.String(), `"apply"`) {
			t.Fatal("invalid review accepted")
		}
	}
}

func TestTelemetryEndpoint(t *testing.T) {
	calls := 0
	e := endpoint{clients: clients{netip.MustParseAddr("10.0.0.7"): true}, authorization: "Bearer sample",
		read: func(ctx context.Context, v string) ([]byte, error) { calls++; return []byte("sample" + v), nil }}
	req := func(method, path, view, auth string) int {
		r := httptest.NewRequest(method, path, nil)
		r.RemoteAddr = "10.0.0.7:1234"
		r.TLS = &tls.ConnectionState{}
		r.Header.Set("Authorization", auth)
		if view != "" {
			r.Header.Set("X-TimeCard-View", view)
		}
		w := httptest.NewRecorder()
		e.ServeHTTP(w, r)
		return w.Code
	}
	const sa = "/v1/sa53"
	const snap = "/v1/snapshot"
	a := e.authorization
	if req("POST", sa, "", a) != 404 || req("GET", snap, "atomic", a) != 404 || calls != 0 {
		t.Fatal("unexpected route")
	}
	e.atomic = func(ctx context.Context) ([]byte, error) { calls++; return []byte("atomic"), nil }
	if req("GET", sa, "", a) != 404 || req("POST", sa, "", "") != 401 || req("POST", sa, "sky", a) != 404 ||
		req("POST", sa, "", a) != 200 || req("POST", sa, "", a) != 429 || calls != 1 {
		t.Fatal("SA53 gating")
	}
	for _, v := range []string{"", "sky", "sky", "sensors", "mro50", ""} {
		if req("GET", snap, v, a) != 200 {
			t.Fatal("view")
		}
	}
	if calls != 6 {
		t.Fatal("cross-view cache")
	}
	for v := range artViews {
		if req("GET", snap, v, a) != 404 {
			t.Fatal("secondary role requires local opt-in")
		}
	}
	e.artInstruments = true
	for _, v := range []string{"art", "art-sky", "sky", "art-sky", "art-sensors", "art-mro50"} {
		if req("GET", snap, v, a) != 200 {
			t.Fatal(v)
		}
	}
	if calls != 12 || req("GET", snap, "art-sa53", a) != 404 || req("POST", sa, "art", a) != 404 ||
		req("GET", snap, "art-sky", "") != 401 || req("GET", snap, "art-123", a) != 404 {
		t.Fatal("secondary routing, authentication or cache separation")
	}
}
