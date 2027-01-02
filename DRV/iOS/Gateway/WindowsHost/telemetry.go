// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"encoding/json"
	"strconv"
)

type Inventory struct {
	GNSS    bool   `json:"gnss_telemetry"`
	Fix     string `json:"gnss_fix"`
	Visible *int   `json:"satellites_seen"`
	Used    *int   `json:"satellites_locked"`
	Clock   struct{ Active string }
	SMA     []struct {
		Connector         int
		Present, Disabled bool
		Direction         string
		Function          string `json:"function_name"`
	}
	Frequency []struct {
		Counter int
		State   string
		Hz      *float64 `json:"measurement_hz"`
	}
}

func (s Inventory) addInventory(row map[string]any) {
	if s.GNSS {
		row["fix"], row["visible"], row["used"] = s.Fix, s.Visible, s.Used
	}
	if s.Clock.Active != "" {
		row["reference"] = s.Clock.Active
	}
	var seen [5]bool
	for _, v := range s.SMA {
		n := v.Connector
		if !v.Present || n < 1 || n > 4 || seen[n] {
			continue
		}
		seen[n] = true
		if v.Disabled {
			v.Function = "Disabled"
		}
		row["routes"] = append(row["routes"].([]any), map[string]any{"id": strconv.Itoa(n), "direction": v.Direction, "function": v.Function})
	}
	seen = [5]bool{}
	for _, v := range s.Frequency {
		n := v.Counter
		if n < 1 || n > 4 || seen[n] {
			continue
		}
		seen[n] = true
		if v.State != "valid" {
			v.Hz = nil
		}
		row["frequencies"] = append(row["frequencies"].([]any), map[string]any{"id": strconv.Itoa(n), "state": v.State, "hz": v.Hz})
	}
}

var workspaces = map[string]string{"sky": "gnss-sky", "sensors": "leds", "mro50": "atomic"}

type environment struct {
	IsPresent, IsValid, HasValidCrc, HasCompensatedPressure, HasHumidity, HasOverflow, IsConversionReady bool
	TemperatureCelsius, HumidityPercent, DewPointCelsius, PressureHectopascals                           *float64
	VoltageVolts, CurrentAmps, PowerWatts                                                                *float64
}
type boardSensors struct {
	Temperatures                    []environment
	Humidity, Pressure, Environment environment
	Rail12                          environment `json:"12 V"`
	Rail5                           environment `json:"5 V"`
	Rail33                          environment `json:"3.3 V"`
}

func (s boardSensors) metrics() map[string]float64 {
	out := map[string]float64{}
	add := func(key string, v *float64, min, max float64) {
		if v != nil && *v >= min && *v <= max {
			out[key] = *v
		}
	}
	for i, t := range s.Temperatures {
		if i < 3 && t.IsValid && t.IsPresent {
			add("board"+strconv.Itoa(i+1), t.TemperatureCelsius, -100, 200)
		}
	}
	if h := s.Humidity; h.IsValid && h.IsPresent && h.HasValidCrc {
		add("humidityTemp", h.TemperatureCelsius, -100, 200)
		add("humidity", h.HumidityPercent, 0, 100)
		add("dew", h.DewPointCelsius, -150, 150)
	}
	if p := s.Pressure; p.IsValid && p.IsPresent && p.HasValidCrc {
		add("pressureTemp", p.TemperatureCelsius, -100, 200)
		if p.HasCompensatedPressure {
			add("pressure", p.PressureHectopascals, 1, 2000)
		}
	}
	if e := s.Environment; e.IsValid && e.IsPresent && e.IsConversionReady {
		add("ambient", e.TemperatureCelsius, -100, 200)
		if e.HasHumidity {
			if _, ok := out["humidity"]; !ok {
				add("humidity", e.HumidityPercent, 0, 100)
				add("dew", e.DewPointCelsius, -150, 150)
			}
		}
		if _, ok := out["pressure"]; !ok {
			add("pressure", e.PressureHectopascals, 1, 2000)
		}
	}
	for name, r := range map[string]environment{"12": s.Rail12, "5": s.Rail5, "3.3": s.Rail33} {
		if r.IsValid && r.IsPresent && r.IsConversionReady && !r.HasOverflow {
			add("v"+name, r.VoltageVolts, 0, 60)
			add("a"+name, r.CurrentAmps, -100, 100)
			add("w"+name, r.PowerWatts, -1000, 1000)
		}
	}
	return out
}

type workspace struct {
	Service, Workspace string
	Cap                struct{ BoardProfile int }
	Board              boardSensors `json:"Board sensors"`
	Sky                struct {
		Waiting     bool
		Port, Epoch *int
		Satellites  []struct {
			Constellation, ID       string
			Elevation, Azimuth, CN0 *int
			Used                    *bool
		}
	}
}

func addWorkspace(dec *json.Decoder, row map[string]any, service, view string) {
	var response frame[workspace]
	if workspaces[view] == "" || dec.Decode(&response) != nil || !response.OK || response.Protocol != 1 {
		return
	}
	w := response.Data
	if w.Service != service || w.Workspace != workspaces[view] || w.Cap.BoardProfile <= 0 || w.Cap.BoardProfile != row["profile"] {
		return
	}
	if view == "sensors" {
		row["sensors"] = w.Board.metrics()
		return
	}
	sky := w.Sky
	if sky.Waiting || sky.Port == nil || *sky.Port != 0 || sky.Epoch == nil || *sky.Epoch < 0 || *sky.Epoch >= 604800000 || len(sky.Satellites) > 255 {
		return
	}
	codes := map[string]string{"GPS": "GP", "Galileo": "GA", "GLONASS": "GL", "BeiDou": "GB", "SBAS": "SB", "QZSS": "QZ", "NavIC": "IN", "IMES": "IM"}
	list := []any{}
	seen := map[string]bool{}
	for _, sat := range sky.Satellites {
		prefix := codes[sat.Constellation]
		n, err := strconv.Atoi(sat.ID)
		if prefix == "" || err != nil || n < 1 || n > 255 || sat.Elevation == nil || sat.Azimuth == nil || sat.CN0 == nil {
			continue
		}
		el, az, snr := *sat.Elevation, *sat.Azimuth, *sat.CN0
		if el < 0 || el > 90 || az < 0 || az >= 360 || snr < 0 || snr > 99 {
			continue
		}
		id := prefix + strconv.Itoa(n)
		if seen[id] {
			continue
		}
		seen[id] = true
		list = append(list, map[string]any{"id": id, "el": el, "az": az, "snr": snr, "used": sat.Used})
	}
	if len(list) > 0 && len(list) <= 128 {
		row["satellites"] = list
		row["skyEpoch"] = *sky.Epoch
	}
}
