// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"math"
	"os/exec"
	"slices"
	"time"
)

const bridge = `C:\Program Files\Time Card Studio\Remote Bridge\TimeCardRemoteBridge.exe`

type frame[T any] struct {
	Protocol int
	OK       bool
	Data     T
}

type selection struct {
	Platform, Service, Board, Driver string
	Connected                        bool
	Features, Capabilities           []string
	BoardProfile                     int `json:"board_profile"`
	Cards                            []struct {
		ID         string
		Accessible bool
	}
	Seconds     int64  `json:"phc_seconds,string"`
	Nanoseconds *int64 `json:"phc_nanoseconds"`
	Before      int64  `json:"system_before_ns,string"`
	After       int64  `json:"system_after_ns,string"`
	Locked      *bool  `json:"clock_sync"`
	Inventory
}
type reading struct {
	Service, Chip                                             string
	Quaternion, Acceleration, Linear, Gravity, Gyro, Magnetic []*float64
	Calibration                                               *int
	Temperature                                               *float64
}

func (s selection) valid(id string) bool {
	if !s.Connected || s.Platform != "windows" || s.Service != id || s.Board == "" {
		return false
	}
	count := 0
	for _, c := range s.Cards {
		if c.ID == id {
			if !c.Accessible {
				return false
			}
			count++
		}
	}
	return count == 1 && s.Before > 0 && s.After >= s.Before && s.After-s.Before < 10_000_000 &&
		s.Nanoseconds != nil && *s.Nanoseconds >= 0 && *s.Nanoseconds < 1e9 &&
		s.Seconds > 0 && s.Seconds < math.MaxInt64/1_000_000_000
}

func axes(values []*float64, names string) map[string]float64 {
	if len(values) != len(names) {
		return nil
	}
	result := map[string]float64{}
	for i, v := range values {
		if v == nil || math.Abs(*v) >= 1e7 {
			return nil
		}
		result[names[i:i+1]] = *v
	}
	return result
}

func (m reading) motion(card selection) map[string]any {
	if m.Service != card.Service || (m.Chip != "BNO08x" && m.Chip != "BNO055") ||
		!slices.Contains(card.Features, "imu-read-v1") || !slices.Contains(card.Capabilities, "Fused IMU") {
		return nil
	}
	q := axes(m.Quaternion, "xyzw")
	var norm float64
	for _, v := range q {
		norm += v * v
	}
	if norm < 0.64 || norm > 1.44 {
		return nil
	}
	imu := map[string]any{"chip": m.Chip, "wiwi": m.Chip == "BNO08x" && card.BoardProfile == 4, "quaternion": q}
	for name, raw := range map[string][]*float64{"acceleration": m.Acceleration, "linear": m.Linear,
		"gravity": m.Gravity, "gyro": m.Gyro, "magnetic": m.Magnetic} {
		if vector := axes(raw, "xyz"); vector != nil {
			imu[name] = vector
		}
	}
	if m.Calibration != nil && *m.Calibration >= 0 && *m.Calibration <= 3 {
		imu["calibration"] = *m.Calibration
	}
	if m.Temperature != nil {
		imu["temperature"] = *m.Temperature
	}
	return imu
}

func decodeReport(data []byte, service string) (map[string]any, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	return decodeCard(dec, service)
}

func decodeCard(dec *json.Decoder, service string) (map[string]any, error) {
	var first frame[selection]
	if dec.Decode(&first) != nil || !first.OK || first.Protocol != 1 || !first.Data.valid(service) {
		return nil, errors.New("selected Time Card unavailable")
	}
	s := first.Data
	epoch := s.Seconds*1_000_000_000 + *s.Nanoseconds
	width := s.After - s.Before
	row := map[string]any{"id": "pci-" + service, "name": s.Board, "source": "Windows PHC", "driver": s.Driver,
		"phase": epoch - (s.Before + width/2), "width": width, "epoch": epoch, "locked": s.Locked,
		"pins": []string{}, "routes": []any{}, "frequencies": []any{}}
	s.addInventory(row)
	row["profile"] = s.BoardProfile
	// Optional motion failures leave the PHC available, never the previous pose.
	var second frame[reading]
	if dec.Decode(&second) == nil && second.OK && second.Protocol == 1 {
		if imu := second.Data.motion(s); imu != nil {
			row["imu"] = imu
		}
	}
	return row, nil
}

// The card and executable are fixed locally. Only named read-only
// workspaces can be added to the two standard requests.
func readCard(ctx context.Context, service string) (map[string]any, error) {
	return readView(ctx, service, "")
}

func readView(ctx context.Context, service, view string) (map[string]any, error) {
	var requests bytes.Buffer
	for _, op := range []string{"snapshot", "imu-read"} {
		if err := json.NewEncoder(&requests).Encode(map[string]string{"op": op, "service": service}); err != nil {
			return nil, err
		}
	}
	if name := workspaces[view]; name != "" {
		if err := json.NewEncoder(&requests).Encode(map[string]string{"op": "workspace", "service": service, "workspace": name}); err != nil {
			return nil, err
		}
	}
	cmd := exec.CommandContext(ctx, bridge)
	cmd.Stdin = &requests
	data, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	row, err := decodeCard(dec, service)
	if err == nil {
		addWorkspace(dec, row, service, view)
	}
	return row, err
}

func supportsSA53(profile int) bool {
	return profile == 1 || profile == 3 || profile == 4
}

func snapshot(ctx context.Context, service, view string, atomic bool, secondaryART string, instruments bool) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	subview, secondary := artViews[view]
	if secondary {
		if !instruments || secondaryART == "" || secondaryART == service {
			return nil, errors.New("secondary card not enabled")
		}
		service, view, atomic = secondaryART, subview, false
	}
	primaryView := view
	if view == "mro50" {
		primaryView = ""
	}
	row, err := readView(ctx, service, primaryView)
	if err != nil {
		return nil, err
	}
	if secondary && row["profile"] != 2 {
		return nil, errors.New("configured ART profile unavailable")
	}
	result := map[string]any{"version": 1, "transport": "direct", "sampled": float64(time.Now().UnixMilli()) / 1000,
		"clocks": []any{row}, "satellites": []any{}, "warnings": []string{}, "telemetry": true,
		"sa53Enabled": atomic && supportsSA53(row["profile"].(int))}
	art := secondaryART
	if row["profile"] == 2 {
		art = service
	}
	if art != "" {
		result["artCard"] = "pci-" + art
		result["artInstruments"] = instruments && secondaryART != "" && (secondary || service != art)
		if view == "mro50" {
			if status := readART(ctx, art); status != nil {
				result["mro50"] = status
			} else {
				result["warnings"] = []string{"ART FPGA readback unavailable. Check the selected card and bridge."}
			}
		}
	}
	for _, k := range []string{"skyEpoch", "satellites"} {
		if v, ok := row[k]; ok {
			result[k] = v
			delete(row, k)
		}
	}
	return json.Marshal(result)
}
