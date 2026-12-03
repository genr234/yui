package handlers

import (
	"encoding/json"

	"kiosk/controller/internal/metrics"
)

// SystemStatsCommand returns a live snapshot of kiosk CPU, GPU, and RAM usage
// plus the active native game process's CPU and RAM when a game is running.
type SystemStatsCommand struct{}

func (SystemStatsCommand) Name() string { return "system.stats" }

func (SystemStatsCommand) Handle(r *Registry, _ json.RawMessage) (any, error) {
	var pid int
	var appID string
	if mgr := r.nativeIfStarted(); mgr != nil {
		pid, appID = mgr.ActiveProcess()
	}
	return r.metricsSampler().Sample(pid, appID), nil
}

// HudStatsGetCommand reports whether the live performance HUD is currently on.
type HudStatsGetCommand struct{}

func (HudStatsGetCommand) Name() string { return "hud.stats.get" }

func (HudStatsGetCommand) Handle(r *Registry, _ json.RawMessage) (any, error) {
	return map[string]any{"enabled": r.HudStats()}, nil
}

// HudStatsSetCommand turns the live performance HUD on or off, notifying both
// the kiosk overlay and connected phones.
type HudStatsSetCommand struct{}

func (HudStatsSetCommand) Name() string { return "hud.stats.set" }

func (HudStatsSetCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p struct {
		Enabled bool `json:"enabled"`
	}
	if len(params) > 0 {
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, err
		}
	}
	r.SetHudStats(p.Enabled, "")
	return map[string]any{"enabled": p.Enabled}, nil
}

func (r *Registry) metricsSampler() *metrics.Sampler {
	r.metricsMu.Lock()
	defer r.metricsMu.Unlock()
	if r.metrics == nil {
		r.metrics = metrics.NewSampler()
	}
	return r.metrics
}

func (r *Registry) HudStats() bool {
	r.metricsMu.Lock()
	defer r.metricsMu.Unlock()
	return r.hudStats
}

func (r *Registry) SetHudStats(enabled bool, playerID string) {
	r.metricsMu.Lock()
	r.hudStats = enabled
	r.metricsMu.Unlock()

	r.padMu.Lock()
	hub := r.padRouter
	r.padMu.Unlock()
	if hub != nil {
		hub.SetStats(enabled)
	}
	payload := map[string]any{"enabled": enabled}
	if playerID != "" {
		payload["player_id"] = playerID
	}
	r.Emit("hud.stats", payload)
}

// HudBarsApp is the active foreground app metadata mirrored to standalone
// floating letterbox bar windows (GameTitle, bars opt-out).
type HudBarsApp struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Bars *bool  `json:"bars,omitempty"`
}

// HudBarsAppGetCommand returns the active bars app metadata, or null.
type HudBarsAppGetCommand struct{}

func (HudBarsAppGetCommand) Name() string { return "hud.bars.app.get" }

func (HudBarsAppGetCommand) Handle(r *Registry, _ json.RawMessage) (any, error) {
	r.metricsMu.Lock()
	defer r.metricsMu.Unlock()
	if r.hudBarsApp == nil {
		return nil, nil
	}
	cp := *r.hudBarsApp
	return cp, nil
}

// HudBarsAppSetCommand updates the active bars app metadata and broadcasts it
// to connected standalone bar windows.
type HudBarsAppSetCommand struct{}

func (HudBarsAppSetCommand) Name() string { return "hud.bars.app.set" }

func (HudBarsAppSetCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p struct {
		App *HudBarsApp `json:"app"`
	}
	if len(params) > 0 {
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, err
		}
	}
	var next *HudBarsApp
	if p.App != nil && p.App.ID != "" {
		cp := *p.App
		next = &cp
	}
	r.metricsMu.Lock()
	r.hudBarsApp = next
	r.metricsMu.Unlock()
	r.Emit("hud.bars.app", next)
	return next, nil
}
