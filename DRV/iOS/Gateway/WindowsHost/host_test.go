// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"net"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"
)

const clockFrame = `{"protocol":1,"ok":true,"data":{"service":"8","platform":"windows","connected":true,
"cards":[{"id":"7","accessible":true},{"id":"8","accessible":true}],"board":"WiWi","board_profile":4,
"features":["imu-read-v1"],"capabilities":["Fused IMU"],"phc_seconds":"1800000000","phc_nanoseconds":27,
"system_before_ns":"1800000000000000000","system_after_ns":"1800000000000000020"}}`
const imuFrame = `{"protocol":1,"ok":true,"data":{"service":"8","chip":"BNO08x",
"quaternion":[0,0,0,1],"linear":[1,2,3],"calibration":2}}`

func TestDiscoveryHint(t *testing.T) {
	if string(discoveryHint(net.ParseIP("10.0.0.8"))) != "TimeCardStudio/1 10.0.0.8" {
		t.Fatal("expected just the protocol and bound host")
	}
}

func TestPinnedCard(t *testing.T) {
	row, err := decodeReport([]byte(clockFrame+"\n"+imuFrame), "8")
	if err != nil || row["id"] != "pci-8" || row["phase"] != int64(17) {
		t.Fatal("wrong PHC", err)
	}
	imu := row["imu"].(map[string]any)
	if imu["wiwi"] != true || imu["quaternion"].(map[string]float64)["w"] != 1 ||
		imu["linear"].(map[string]float64)["z"] != 3 {
		t.Fatal("wrong pose")
	}
	for _, bad := range []string{strings.Replace(clockFrame, `"service":"8"`, `"service":"7"`, 1),
		strings.Replace(clockFrame, `"id":"8"`, `"id":"9"`, 1), strings.ReplaceAll(clockFrame, "true", "false"),
		strings.Replace(clockFrame, "1800000000000000020", "1800000000020000000", 1)} {
		if _, err := decodeReport([]byte(bad+"\n"+imuFrame), "8"); err == nil {
			t.Fatal("accepted invalid clock")
		}
	}
	for _, bad := range []string{"", `{"ok":false}`, strings.Replace(imuFrame, `"8"`, `"7"`, 1),
		strings.Replace(imuFrame, "0,0,0,1", "0,0,0,0", 1), strings.Replace(imuFrame, "0,0,0,1", "null,0,0,1", 1)} {
		r, err := decodeReport([]byte(clockFrame+"\n"+bad), "8")
		if err != nil || r["imu"] != nil || r["id"] != "pci-8" {
			t.Fatal("motion failure affected clock")
		}
	}
}

func TestPhone(t *testing.T) {
	calls := 0
	e := endpoint{clients: clients{netip.MustParseAddr("10.0.0.7"): true}, authorization: "Bearer sample", read: func(context.Context, string) ([]byte, error) {
		calls++
		if calls > 1 {
			return nil, errors.New("no hardware")
		}
		return []byte("sample"), nil
	}}
	get := func(client, method, path, auth string) int {
		r := httptest.NewRequest(method, path, nil)
		r.TLS = &tls.ConnectionState{}
		r.RemoteAddr = client + ":1234"
		r.Header.Set("Authorization", auth)
		w := httptest.NewRecorder()
		e.ServeHTTP(w, r)
		return w.Code
	}
	const phone = "10.0.0.7"
	const path = "/v1/snapshot"
	if get("10.0.0.8", "GET", path, e.authorization) != 403 || get(phone, "GET", path, "") != 401 ||
		get(phone, "POST", path, e.authorization) != 404 || get(phone, "GET", path+"?card=other", e.authorization) != 404 || calls != 0 {
		t.Fatal("unexpected access")
	}
	if get(phone, "GET", path, e.authorization) != 200 || get(phone, "GET", path, e.authorization) != 200 || calls != 1 {
		t.Fatal("cache")
	}
	e.last = time.Time{}
	if get(phone, "GET", path, e.authorization) != 503 || calls != 2 {
		t.Fatal("stale sample")
	}
}

func TestPairing(t *testing.T) {
	previous, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chdir(t.TempDir()); err != nil {
		t.Fatal(err)
	}
	defer os.Chdir(previous)
	ip := net.ParseIP("10.0.0.8")
	if err := initialize(ip, "8"); err != nil {
		t.Fatal(err)
	}
	if initialize(ip, "8") == nil {
		t.Fatal("replaced existing identity")
	}
	cert, token, err := credentials(ip, "8")
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(cert.Certificate[0])
	data, err := os.ReadFile("pairing.txt")
	if err != nil || strings.TrimSpace(string(data)) != "https://10.0.0.8:9462/v1/snapshot#"+hex.EncodeToString(digest[:])+"."+token {
		t.Fatal("incorrect pairing")
	}
	if _, _, err := credentials(ip, "9"); err == nil {
		t.Fatal("wrong service")
	}
	if _, _, err := credentials(net.ParseIP("10.0.0.9"), "8"); err == nil {
		t.Fatal("wrong host")
	}
}
