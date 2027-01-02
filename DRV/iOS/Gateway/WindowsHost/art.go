// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os/exec"
)

// ART reads use the unprivileged bridge only. No UART operation, lease
// change or adjustment is involved. The phone cannot choose a service ID.
func readART(ctx context.Context, service string) map[string]any {
	var requests bytes.Buffer
	enc := json.NewEncoder(&requests)
	if enc.Encode(map[string]string{"op": "snapshot", "service": service}) != nil ||
		enc.Encode(map[string]string{"op": "workspace", "workspace": "atomic", "service": service}) != nil {
		return nil
	}
	cmd := exec.CommandContext(ctx, bridge)
	cmd.Stdin = &requests
	data, err := cmd.Output()
	if err != nil || ctx.Err() != nil {
		return nil
	}
	return decodeART(data, service)
}

func decodeART(data []byte, service string) map[string]any {
	dec := json.NewDecoder(bytes.NewReader(data))
	var first frame[selection]
	if dec.Decode(&first) != nil || !first.OK || first.Protocol != 1 ||
		!first.Data.valid(service) || first.Data.BoardProfile != 2 {
		return nil
	}
	var status frame[struct {
		Service, Workspace string
		Cap                struct {
			BoardProfile, OscillatorType int
			HasDirectMro50               bool
		}
		Oscillator struct {
			IsPresent, IsFineValid, IsCoarseValid            bool
			IsEnabled, IsLocked, IsSerialRouteEnabled        *bool
			TemperatureRaw, FineAdjustment, CoarseAdjustment *uint32
		}
		Phase struct {
			IsPresent, IsPhaseValid bool
			IsEnabled               *bool
			PhaseNanoseconds        *float64
		}
	}]
	if dec.Decode(&status) != nil || !status.OK || status.Protocol != 1 {
		return nil
	}
	w := status.Data
	m := w.Oscillator
	if w.Service != service || w.Workspace != "atomic" || w.Cap.BoardProfile != 2 ||
		!w.Cap.HasDirectMro50 || w.Cap.OscillatorType != 2 || !m.IsPresent {
		return nil
	}
	out := map[string]any{"enabled": m.IsEnabled, "locked": m.IsLocked, "serialRoute": m.IsSerialRouteEnabled, "temperature": m.TemperatureRaw}
	if m.IsFineValid {
		out["fine"] = m.FineAdjustment
	}
	if m.IsCoarseValid {
		out["coarse"] = m.CoarseAdjustment
	}
	if p := w.Phase; p.IsPresent && p.IsEnabled != nil {
		out["phaseEnabled"] = *p.IsEnabled
		if *p.IsEnabled && p.IsPhaseValid {
			out["phaseNS"] = p.PhaseNanoseconds
		}
	}
	return out
}
