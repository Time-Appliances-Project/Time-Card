// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"context"
	"encoding/json"
	"os"
	"sync"
	"time"
)

// Local, opt-in delivery check. No peer or service IDs, tokens, coordinates,
// measurements or raw replies. Never read or overwrite an existing report.
func observeViews(ctx context.Context, until time.Time) func(string, []byte) {
	f, err := os.OpenFile("check-views.json", os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return nil
	}
	var mu sync.Mutex
	type summary struct {
		Replies       int
		LastUTC       time.Time
		MaxSatellites int
		ARTStatus     bool
	}
	counts := map[string]summary{}
	go func() {
		select {
		case <-ctx.Done():
		case <-time.After(time.Until(until)):
		}
		mu.Lock()
		defer mu.Unlock()
		info, err := f.Stat()
		f.Close()
		if current, e := os.Lstat(f.Name()); err == nil && e == nil && os.SameFile(info, current) {
			os.Remove(f.Name())
		}
	}()
	return func(view string, body []byte) {
		mu.Lock()
		defer mu.Unlock()
		if !time.Now().Before(until) || ctx.Err() != nil {
			return
		}
		if view == "" {
			view = "primary"
		}
		var response struct {
			Satellites []json.RawMessage
			MRO50      *struct{}
		}
		if json.Unmarshal(body, &response) != nil {
			return
		}
		s := counts[view]
		s.Replies++
		s.LastUTC = time.Now().UTC()
		s.MaxSatellites = max(s.MaxSatellites, len(response.Satellites))
		s.ARTStatus = s.ARTStatus || response.MRO50 != nil
		counts[view] = s
		if b, err := json.Marshal(counts); err == nil {
			if _, err := f.WriteAt(b, 0); err == nil {
				f.Truncate(int64(len(b)))
			}
		}
	}
}
