// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"
)

var unavailable = errors.New("SA5x status unavailable")

// The only reviewed operation is a fixed, argument-free oscillator query.
// Never pass client data to the bridge or forward its review or raw reply.
func readAtomic(ctx context.Context, service string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 18*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bridge, "--control")
	input, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	output, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		return nil, err
	}
	result, err := atomicQuery(input, output, service)
	input.Close()
	if cmd.Wait() != nil || err != nil {
		return nil, unavailable
	}
	return result, nil
}

func atomicQuery(input io.Writer, output io.Reader, service string) ([]byte, error) {
	dec := json.NewDecoder(io.LimitReader(output, 1024*1024))
	enc := json.NewEncoder(input)
	query := func(req map[string]any, dst any) bool {
		req["service"] = service
		res := frame[any]{Data: dst}
		return enc.Encode(req) == nil && dec.Decode(&res) == nil && res.OK && res.Protocol == 1 && res.Data == dst
	}
	var card struct {
		selection
		Actions []string
		Control bool
	}
	if !query(map[string]any{"op": "snapshot"}, &card) || !card.valid(service) || !supportsSA53(card.BoardProfile) || !card.Control ||
		!slices.Contains(card.Actions, "sa53") || !slices.Contains(card.Features, "review-v1") {
		return nil, unavailable
	}
	var port struct {
		Service, Workspace string
		Cap                struct {
			BoardProfile                  int
			HasAtomicUart, HasDirectMro50 bool
		}
		Lease struct{ IsActive *bool }
		UART  struct{ IsPresent bool } `json:"UART 2"`
	}
	if !query(map[string]any{"op": "workspace", "workspace": "atomic"}, &port) ||
		port.Workspace != "atomic" || port.Service != service || port.Cap.BoardProfile != card.BoardProfile ||
		!port.Cap.HasAtomicUart || port.Cap.HasDirectMro50 || port.Lease.IsActive == nil ||
		*port.Lease.IsActive || !port.UART.IsPresent {
		return nil, unavailable
	}
	var prepared struct {
		Review struct{ Service, Token, Summary string }
	}
	if !query(map[string]any{"op": "prepare", "action": "sa53", "args": []string{}}, &prepared) {
		return nil, unavailable
	}
	r := prepared.Review
	if r.Service != service || len(r.Token) == 0 || !strings.HasSuffix(r.Summary, "Query SA5x identity and telemetry on UART 2") {
		return nil, unavailable
	}
	var applied struct {
		Service, Operation, Page string
		Readback                 map[string]any
	}
	if !query(map[string]any{"op": "apply", "token": r.Token}, &applied) ||
		applied.Service != service || applied.Operation != "sa53" || applied.Page != "atomic" {
		return nil, unavailable
	}
	return atomicReport(service, applied.Readback)
}

func atomicReport(service string, raw map[string]any) ([]byte, error) {
	id, _ := raw["Device"].(string)
	if !strings.Contains(strings.ToLower(id), "sa5") {
		return nil, unavailable
	}
	values := map[string]float64{}
	for _, key := range []string{"Locked", "DisciplineLocked", "Disciplining", "PpsInDetected", "Alarms", "Temperature", "PowerSupply", "LockProgress", "JamSyncing", "PhaseMetering", "Phase", "TotalRuntime", "TotalLocktime", "OscTuning"} {
		s, ok := raw[key].(string)
		if !ok {
			continue
		}
		if s == "true" {
			s = "1"
		} else if s == "false" {
			s = "0"
		}
		value, err := strconv.ParseFloat(s, 64)
		if err != nil || math.IsNaN(value) || math.Abs(value) > 1e15 {
			continue
		}
		switch key {
		case "Locked", "DisciplineLocked", "Disciplining", "PpsInDetected", "JamSyncing", "PhaseMetering":
			if value != 0 && value != 1 {
				continue
			}
		case "Alarms":
			if value < 0 || value > math.MaxUint32 || value != math.Trunc(value) {
				continue
			}
		case "TotalRuntime", "TotalLocktime":
			if value < 0 || value != math.Trunc(value) {
				continue
			}
		case "PowerSupply":
			if value < 0 || value > 60000 {
				continue
			}
		case "Temperature":
			if value < -100000 || value > 200000 {
				continue
			}
		case "LockProgress":
			if value < 0 || value > 100 {
				continue
			}
		}
		values[key] = value
	}
	if len(values) == 0 {
		return nil, unavailable
	}
	jam, known := values["JamSyncing"]
	if !known || jam != 0 || values["PpsInDetected"] != 1 || (values["Disciplining"] != 1 && values["PhaseMetering"] != 1) {
		delete(values, "Phase")
	}
	issues, _ := raw["issues"].([]any)
	return json.Marshal(map[string]any{"card": "pci-" + service, "values": values, "issues": len(issues)})
}
