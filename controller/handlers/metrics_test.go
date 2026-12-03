package handlers

import (
	"encoding/json"
	"sync"
	"testing"

	"kiosk/controller/internal/config"
	"kiosk/controller/internal/metrics"
)

type captureEmitter struct {
	mu     sync.Mutex
	events []struct {
		name string
		data any
	}
}

func (e *captureEmitter) Emit(event string, data any) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.events = append(e.events, struct {
		name string
		data any
	}{name: event, data: data})
}

func TestSystemStatsAndHudStatsCommands(t *testing.T) {
	r := NewRegistry(config.Config{ConfigDir: t.TempDir()})
	defer r.Close()

	em := &captureEmitter{}
	r.SetEmitter(em.Emit)

	res, err := r.DispatchAuthenticated("system.stats", nil)
	if err != nil {
		t.Fatalf("system.stats: %v", err)
	}
	sample, ok := res.(metrics.Sample)
	if !ok || sample.SampledAt == "" {
		t.Fatalf("unexpected sample = %#v", res)
	}

	got, err := r.DispatchAuthenticated("hud.stats.get", nil)
	if err != nil {
		t.Fatalf("hud.stats.get: %v", err)
	}
	if m := got.(map[string]any); m["enabled"] != false {
		t.Fatalf("initial hud.stats = %#v", m)
	}

	if _, err := r.DispatchAuthenticated("hud.stats.set", json.RawMessage(`{"enabled":true}`)); err != nil {
		t.Fatalf("hud.stats.set: %v", err)
	}
	if !r.HudStats() {
		t.Fatal("expected HudStats to be true")
	}

	em.mu.Lock()
	defer em.mu.Unlock()
	if len(em.events) != 1 || em.events[0].name != "hud.stats" {
		t.Fatalf("emitted events = %#v", em.events)
	}
}

func TestHudBarsAppCommands(t *testing.T) {
	r := NewRegistry(config.Config{ConfigDir: t.TempDir()})
	defer r.Close()

	em := &captureEmitter{}
	r.SetEmitter(em.Emit)

	got, err := r.DispatchAuthenticated("hud.bars.app.get", nil)
	if err != nil {
		t.Fatalf("hud.bars.app.get: %v", err)
	}
	if got != nil {
		t.Fatalf("initial hud.bars.app = %#v, want nil", got)
	}

	res, err := r.DispatchAuthenticated("hud.bars.app.set", json.RawMessage(`{"app":{"id":"dev.genr.wii-arcade","name":"Wii Arcade","bars":true}}`))
	if err != nil {
		t.Fatalf("hud.bars.app.set: %v", err)
	}
	app, ok := res.(*HudBarsApp)
	if !ok || app == nil || app.ID != "dev.genr.wii-arcade" || app.Name != "Wii Arcade" {
		t.Fatalf("set result = %#v", res)
	}

	got, err = r.DispatchAuthenticated("hud.bars.app.get", nil)
	if err != nil {
		t.Fatalf("hud.bars.app.get after set: %v", err)
	}
	gotApp, ok := got.(HudBarsApp)
	if !ok || gotApp.Name != "Wii Arcade" {
		t.Fatalf("get result = %#v", got)
	}

	if _, err := r.DispatchAuthenticated("hud.bars.app.set", json.RawMessage(`{"app":null}`)); err != nil {
		t.Fatalf("hud.bars.app.set null: %v", err)
	}
	got, err = r.DispatchAuthenticated("hud.bars.app.get", nil)
	if err != nil {
		t.Fatalf("hud.bars.app.get after clear: %v", err)
	}
	if got != nil {
		t.Fatalf("cleared hud.bars.app = %#v, want nil", got)
	}

	em.mu.Lock()
	defer em.mu.Unlock()
	if len(em.events) != 2 || em.events[0].name != "hud.bars.app" || em.events[1].name != "hud.bars.app" {
		t.Fatalf("emitted events = %#v", em.events)
	}
}
