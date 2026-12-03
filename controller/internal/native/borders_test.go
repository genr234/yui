package native

import (
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestComputeBorderRects(t *testing.T) {
	// 16:9 game centred on a 1080x1920 portrait kiosk: 656px top & bottom bars.
	portrait := Screen{W: 1080, H: 1920}
	game := PlaceRect(portrait, 16.0/9.0)
	bars := ComputeBorderRects(game, portrait)
	if bars.Top == nil || *bars.Top != (Rect{X: 0, Y: 0, W: 1080, H: 656}) {
		t.Fatalf("top = %+v", bars.Top)
	}
	if bars.Bottom == nil || *bars.Bottom != (Rect{X: 0, Y: 1264, W: 1080, H: 656}) {
		t.Fatalf("bottom = %+v", bars.Bottom)
	}
	if !bars.Any() {
		t.Fatal("expected Any() to be true")
	}

	// 16:9 game on a 1920x1080 landscape screen: no bars.
	landscape := Screen{W: 1920, H: 1080}
	landBars := ComputeBorderRects(PlaceRect(landscape, 16.0/9.0), landscape)
	if landBars.Any() || landBars.Top != nil || landBars.Bottom != nil {
		t.Fatalf("expected no bars on landscape 16:9, got %+v", landBars)
	}

	// Tiny gap under minBorderHeight is dropped.
	small := ComputeBorderRects(Rect{X: 0, Y: 40, W: 1080, H: 1700}, portrait)
	if small.Top != nil {
		t.Fatalf("expected small top gap dropped, got %+v", small.Top)
	}
	if small.Bottom == nil || small.Bottom.H != 180 {
		t.Fatalf("expected bottom bar 180px, got %+v", small.Bottom)
	}
}

type fakeBorderHost struct {
	mu      sync.Mutex
	started int
	session *fakeBorderSession
}

func (f *fakeBorderHost) Start(scalerPID int) BorderSession {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.started++
	s := &fakeBorderSession{scalerPID: scalerPID, visible: true}
	f.session = s
	return s
}

type fakeBorderSession struct {
	mu        sync.Mutex
	scalerPID int
	visible   bool
	closed    bool
	updates   []BorderRects
	visLog    []bool
}

func (s *fakeBorderSession) Update(game Rect, screen Screen) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.updates = append(s.updates, ComputeBorderRects(game, screen))
}

func (s *fakeBorderSession) SetVisible(v bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.visible = v
	s.visLog = append(s.visLog, v)
}

func (s *fakeBorderSession) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closed = true
}

func TestOverlayTogglesBorderVisibility(t *testing.T) {
	mgr, _ := overlayRig(t)
	s := &session{
		focusStop: make(chan struct{}),
		borders:   &fakeBorderSession{visible: true},
	}
	fb := s.borders.(*fakeBorderSession)

	mgr.mu.Lock()
	mgr.overlay = true
	mgr.mu.Unlock()
	mgr.applyOverlay(s, false)

	fb.mu.Lock()
	if fb.visible {
		fb.mu.Unlock()
		t.Fatal("expected floating borders hidden when overlay is shown")
	}
	fb.mu.Unlock()

	mgr.mu.Lock()
	mgr.overlay = false
	mgr.mu.Unlock()
	mgr.applyOverlay(s, false)

	fb.mu.Lock()
	if !fb.visible {
		fb.mu.Unlock()
		t.Fatal("expected floating borders shown again when overlay hides")
	}
	fb.mu.Unlock()
}

type fakeBorderPlacer struct {
	screen Screen
	gate   <-chan struct{}
}

func (p fakeBorderPlacer) Place(_ int, _ WindowSpec, stop <-chan struct{}, onPlaced func(Rect, Screen)) {
	go func() {
		if p.gate != nil {
			select {
			case <-p.gate:
			case <-stop:
				return
			}
		}
		onPlaced(PlaceRect(p.screen, 16.0/9.0), p.screen)
		<-stop
	}()
}

func TestBorderSessionReceivesPlacementAndClosesOnStop(t *testing.T) {
	root := t.TempDir()
	emuArchive := filepath.Join(root, "emu.zip")
	writeZip(t, emuArchive, runtimeFixture)
	game := filepath.Join(root, "game.rvz")
	if err := os.WriteFile(game, []byte("disc"), 0o644); err != nil {
		t.Fatal(err)
	}

	gate := make(chan struct{})
	bh := &fakeBorderHost{}
	mgr := NewManager(Config{
		RuntimesDir: filepath.Join(root, "runtimes"),
		DataDir:     filepath.Join(root, "data"),
		LogDir:      filepath.Join(root, "logs"),
		Assets: fakeAssets{
			"rt1":   {ID: "rt1", Kind: AssetKindRuntime, Path: emuArchive, Metadata: []byte(`{"runtime":"emu","version":"1"}`)},
			"game1": {ID: "game1", Kind: "game", Path: game},
		},
		Placer:    fakeBorderPlacer{screen: Screen{W: 1080, H: 1920}, gate: gate},
		Borders:   bh,
		StopGrace: 300 * time.Millisecond,
		Command: func(exe string, args []string) *exec.Cmd {
			cmd := exec.Command(os.Args[0], "-test.run=^$")
			cmd.Env = append(os.Environ(), "YUI_NATIVE_HELPER=wait")
			return cmd
		},
	})
	t.Cleanup(func() { _, _ = mgr.Stop("", true) })

	spec := baseSpec()
	spec.Window = &WindowSpec{Aspect: 16.0 / 9.0}
	if _, err := mgr.Launch(spec); err != nil {
		t.Fatalf("Launch: %v", err)
	}

	// Without Lossless Scaling, BorderHost is not started automatically.
	bh.mu.Lock()
	if bh.started != 0 {
		bh.mu.Unlock()
		t.Fatalf("expected 0 border starts without LSFG, got %d", bh.started)
	}
	bh.mu.Unlock()

	// Attach a fake border session (as Windows LSFG launch does) and release
	// the placer so we verify placement forwarding and shutdown cleanup on all OSes.
	fb := &fakeBorderSession{scalerPID: 4242, visible: true}
	mgr.mu.Lock()
	mgr.cur.borders = fb
	mgr.mu.Unlock()
	close(gate)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		fb.mu.Lock()
		n := len(fb.updates)
		fb.mu.Unlock()
		if n > 0 {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}

	fb.mu.Lock()
	if len(fb.updates) == 0 || fb.updates[0].Top == nil || fb.updates[0].Bottom == nil {
		fb.mu.Unlock()
		t.Fatalf("expected top & bottom border rects, got %+v", fb.updates)
	}
	if fb.updates[0].Top.H != 656 || fb.updates[0].Bottom.H != 656 {
		fb.mu.Unlock()
		t.Fatalf("unexpected border heights: %+v", fb.updates[0])
	}
	fb.mu.Unlock()

	if _, err := mgr.Stop("", true); err != nil {
		t.Fatalf("Stop: %v", err)
	}
	deadline = time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		fb.mu.Lock()
		closed := fb.closed
		fb.mu.Unlock()
		if closed {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	fb.mu.Lock()
	if !fb.closed {
		fb.mu.Unlock()
		t.Fatal("expected border session closed after Stop")
	}
	fb.mu.Unlock()
}
