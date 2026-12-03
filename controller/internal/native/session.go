package native

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

// Session states reported in Status.State.
const (
	StateIdle      = "idle"      // no session has run since the controller started
	StatePreparing = "preparing" // extracting the runtime and writing config
	StateRunning   = "running"
	StateStopping  = "stopping"
	StateExited    = "exited"  // clean exit, or stopped on request
	StateCrashed   = "crashed" // exited on its own with a failure
	StateFailed    = "failed"  // could not be started
)

// Audio routes a Spec may ask for. Routing itself belongs to the audio
// service (plan 06); the route is carried on the session for it.
const (
	AudioNone    = "none"
	AudioSpeaker = "speaker"
)

var (
	// ErrBusy means another native session is still active.
	ErrBusy = errors.New("a native session is already running")
	// ErrNotOwner means the caller tried to stop another app's session.
	ErrNotOwner = errors.New("the native session belongs to another app")
)

// Status is the `native.status` result and event payload. It never carries
// a filesystem path.
type Status struct {
	State       string `json:"state"`
	SessionID   string `json:"session_id,omitempty"`
	AppID       string `json:"app_id,omitempty"`
	Runtime     string `json:"runtime,omitempty"`
	Audio       string `json:"audio,omitempty"`
	VirtualPads []int  `json:"virtual_pads,omitempty"`
	StartedAt   string `json:"started_at,omitempty"`
	EndedAt     string `json:"ended_at,omitempty"`
	ExitCode    *int   `json:"exit_code,omitempty"`
	Error       string `json:"error,omitempty"`
	// Saves reports save-file backup for sessions that declared save paths.
	Saves *SaveStatus `json:"saves,omitempty"`
	// LosslessScaling reports the helper process, not whether it is generating frames.
	LosslessScaling string `json:"lossless_scaling,omitempty"`
}

// Active reports whether a session is preparing, running, or stopping.
func (s Status) Active() bool {
	return s.State == StatePreparing || s.State == StateRunning || s.State == StateStopping
}

// ConfigFile is written under the app's data directory before launch.
type ConfigFile struct {
	Path    string `json:"path"`    // relative to {{dataDir}}, forward slashes
	Content string `json:"content"` // template
}

// Spec describes one native session.
type Spec struct {
	AppID       string
	Scope       string // account the data directory belongs to; "" means "local"
	Runtime     string // runtime asset id
	Executable  string // path inside the extracted runtime, forward slashes
	Args        []string
	Files       []ConfigFile
	VirtualPads []int
	Audio       string
	// Saves are paths inside the data directory (relative, forward slashes)
	// that hold the program's save data. They are backed up to the account
	// when the session ends and restored before a launch.
	Saves []string
	// Window, when set, has the program's main window placed borderless at an
	// aspect ratio, centred on the primary screen (see placement.go).
	Window *WindowSpec
	// Install is "" or "shared" (the runtime is extracted once for the kiosk
	// and read-only to the program) or "private" (its files are placed in
	// <dataDir>/runtime/ and the program runs from there).
	Install string
	// Archives are other runtime assets whose files are placed in folders
	// under the data directory before launch, such as add-ons the program
	// loads from a folder. At most 4.
	Archives []ArchiveSpec
	// LosslessScaling is an optional Windows runtime. When LosslessScalingSetup is
	// false, Yui manages a temporary "Yui" AutoScale profile in Settings.xml from
	// LosslessScalingProfile and removes it on exit.
	LosslessScaling        string
	LosslessScalingSetup   bool // start the helper with its settings window visible
	LosslessScalingProfile *LosslessScalingProfile
	// Surfaces are program windows the platform may show on a phone. At most 2.
	Surfaces []SurfaceSpec
}

// ArchiveSpec places the files of one runtime asset in a folder.
type ArchiveSpec struct {
	Asset   string   `json:"asset"`   // empty to remove files previously placed here
	Path    string   `json:"path"`    // relative to {{dataDir}}, forward slashes; not runtime/ itself
	Folders []string `json:"folders"` // optional subset of source folders
}

// Install modes for Spec.Install.
const (
	InstallShared  = "shared"
	InstallPrivate = "private"
)

// SurfaceSpec names a top-level window of the program that can be streamed
// to one player's phone.
type SurfaceSpec struct {
	ID     string `json:"id"`
	Title  string `json:"title"` // RE2 pattern matched against window titles
	Hidden bool   `json:"hidden"`
	Width  int    `json:"width,omitempty"`
	Height int    `json:"height,omitempty"`
}

// Info describes a running session to observers.
type Info struct {
	ID          string
	AppID       string
	PID         int
	VirtualPads []int
	Audio       string
	// Assets are the asset ids the session uses (runtime and templates).
	Assets []string
	// Surfaces are the windows the spec declared.
	Surfaces []SurfaceSpec
}

// Observer is told when a session's process starts and after it ends. The
// input hub implements it to push and pop the session's focus-stack
// provider; the audio service can use it to capture the process. Calls are
// made without Manager locks held, in order: SessionStarted, then
// SessionEnded for the same session.
type Observer interface {
	SessionStarted(Info)
	SessionEnded(Info, Status)
}

// Config holds a Manager's dependencies.
type Config struct {
	RuntimesDir string // <ConfigDir>/runtimes
	DataDir     string // <ConfigDir>/native/data; sessions get <DataDir>/<scope>/<app>
	LogDir      string // <ConfigDir>/native/logs; stdout/stderr per app
	Assets      AssetSource
	VirtualPads VirtualPadResolver
	Focus       Focuser
	// Placer applies Spec.Window. Default: none (SystemPlacer on a kiosk).
	Placer Placer
	// Borders hosts floating topmost Yui letterbox bars when a fullscreen
	// scaler (Lossless Scaling) covers the main kiosk browser window.
	Borders BorderHost
	// OnWindow receives a WindowEvent when a placement is applied or changes,
	// and one with a nil Rect when every session ends.
	OnWindow func(WindowEvent)
	OnStatus func(Status)
	Limits   Limits
	// SaveRemote backs saves up to the account; nil disables backup.
	SaveRemote SaveRemote
	SaveLimits SaveLimits
	// StopGrace is how long Stop waits after the graceful request before
	// killing. Default 10 s.
	StopGrace time.Duration
	// Command builds the process. Tests replace it; default exec.Command.
	Command func(exe string, args []string) *exec.Cmd
	Now     func() time.Time
}

// Manager runs at most one native session at a time.
type Manager struct {
	cfg      Config
	runtimes *Runtimes

	mu        sync.Mutex
	status    Status
	cur       *session
	pads      VirtualPadResolver
	observers map[int]Observer
	nextObs   int

	emitMu sync.Mutex

	// Save backup: saveMu serialises restore and upload, saveWG tracks
	// background uploads, lastSaves is what native.saves.backup acts on.
	saveMu    sync.Mutex
	saveWG    sync.WaitGroup
	lastSaves *saveTarget

	// overlay: the kiosk's page should be above the program (overlay.go);
	// focusMu keeps those focus moves in order.
	overlay bool
	focusMu sync.Mutex
}

type session struct {
	info              Info
	cmd               *exec.Cmd
	scaler            *exec.Cmd
	scalerPID         int
	scalerDone        chan struct{}
	scalerLogFile     *os.File
	scalerProfilePath string
	skipFocusHold     bool
	borders           BorderSession
	stopRequested     bool
	done              chan struct{}
	focusStop         chan struct{}
	focus             FocusToken
	skip              []*regexp.Regexp // surface window titles focus must not pick
	// hold keeps the game in front (FocusKeeper); guarded by Manager.focusMu.
	holdRelease chan struct{}
	holdDone    chan struct{}
	logFile     *os.File
	saves       *saveTarget

	// Window placement: reports are dropped once the session has ended.
	windowMu     sync.Mutex
	windowEnded  bool
	windowScreen Screen
}

// NewManager returns an idle Manager.
func NewManager(cfg Config) *Manager {
	if cfg.Focus == nil {
		cfg.Focus = noFocus{}
	}
	if cfg.Placer == nil {
		cfg.Placer = noPlacer{}
	}
	if cfg.Borders == nil {
		cfg.Borders = noBorderHost{}
	}
	if cfg.StopGrace <= 0 {
		cfg.StopGrace = 10 * time.Second
	}
	if cfg.Command == nil {
		cfg.Command = func(exe string, args []string) *exec.Cmd { return exec.Command(exe, args...) }
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	pads := cfg.VirtualPads
	if pads == nil {
		pads = noVirtualPads{}
	}
	return &Manager{
		cfg:       cfg,
		runtimes:  &Runtimes{Root: cfg.RuntimesDir, Limits: cfg.Limits},
		status:    Status{State: StateIdle},
		pads:      pads,
		observers: map[int]Observer{},
	}
}

// SetVirtualPads installs the resolver for {{virtualPad:<n>}}. nil restores
// the default, which fails with ErrVirtualPadsNotAttached.
func (m *Manager) SetVirtualPads(r VirtualPadResolver) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r == nil {
		r = noVirtualPads{}
	}
	m.pads = r
}

// AddObserver registers o and returns a function that removes it.
func (m *Manager) AddObserver(o Observer) func() {
	m.mu.Lock()
	defer m.mu.Unlock()
	id := m.nextObs
	m.nextObs++
	m.observers[id] = o
	return func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		delete(m.observers, id)
	}
}

// Status returns the current or most recent session's status.
func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.statusLocked()
}

// ActiveProcess returns the running native program's PID and app ID, or 0 and
// "" when no native process is currently active.
func (m *Manager) ActiveProcess() (int, string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.cur == nil || m.status.State != StateRunning {
		return 0, ""
	}
	return m.cur.info.PID, m.cur.info.AppID
}

func (m *Manager) statusLocked() Status {
	st := m.status
	st.VirtualPads = append([]int(nil), st.VirtualPads...)
	if st.Saves != nil {
		cp := *st.Saves
		st.Saves = &cp
	}
	return st
}

// InUse reports whether the active session uses the asset. The asset
// syncer asks before deleting a file that left the manifest.
func (m *Manager) InUse(assetID string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.cur == nil {
		return false
	}
	for _, id := range m.cur.info.Assets {
		if id == assetID {
			return true
		}
	}
	return false
}

// publish sends the latest status. emitMu keeps events in order, and each
// event reads the status under it, so the last event is always current.
func (m *Manager) publish() {
	if m.cfg.OnStatus == nil {
		return
	}
	m.emitMu.Lock()
	defer m.emitMu.Unlock()
	m.cfg.OnStatus(m.Status())
}

func (m *Manager) observerList() []Observer {
	out := make([]Observer, 0, len(m.observers))
	for _, o := range m.observers {
		out = append(out, o)
	}
	return out
}

func (m *Manager) now() string {
	return m.cfg.Now().UTC().Format(time.RFC3339)
}

// Launch prepares and starts a session. It returns once the process has
// started (or failed to). The returned error is safe to show to apps.
func (m *Manager) Launch(spec Spec) (Status, error) {
	if err := normalizeSpec(&spec); err != nil {
		return m.Status(), err
	}

	m.mu.Lock()
	if m.cur != nil {
		st := m.statusLocked()
		m.mu.Unlock()
		return st, ErrBusy
	}
	s := &session{
		info: Info{
			ID:          newSessionID(),
			AppID:       spec.AppID,
			VirtualPads: spec.VirtualPads,
			Audio:       spec.Audio,
			Assets:      []string{spec.Runtime},
			Surfaces:    append([]SurfaceSpec(nil), spec.Surfaces...),
		},
		done:      make(chan struct{}),
		focusStop: make(chan struct{}),
		skip:      surfaceTitlePatterns(spec.Surfaces),
	}
	for _, archive := range spec.Archives {
		if archive.Asset != "" {
			s.info.Assets = appendUnique(s.info.Assets, archive.Asset)
		}
	}
	if spec.LosslessScaling != "" {
		s.info.Assets = appendUnique(s.info.Assets, spec.LosslessScaling)
	}
	m.cur = s
	if len(spec.Saves) > 0 {
		s.saves = &saveTarget{
			sessionID: s.info.ID, appID: spec.AppID, runtime: spec.Runtime,
			scopeDir: filepath.Join(m.cfg.DataDir, spec.Scope),
			dataDir:  filepath.Join(m.cfg.DataDir, spec.Scope, spec.AppID),
			saves:    spec.Saves,
		}
	}
	m.lastSaves = s.saves
	m.status = Status{
		State:       StatePreparing,
		SessionID:   s.info.ID,
		AppID:       spec.AppID,
		Runtime:     spec.Runtime,
		Audio:       spec.Audio,
		VirtualPads: spec.VirtualPads,
	}
	pads := m.pads
	m.mu.Unlock()
	m.publish()

	cmd, logFile, assets, err := m.prepare(spec, pads, s.saves)
	var scaler *exec.Cmd
	var scalerLogFile *os.File
	scalerProfilePath := ""
	scalerState := ""
	if err == nil && spec.LosslessScaling != "" {
		if runtime.GOOS != "windows" {
			scalerState = "unsupported"
		} else {
			var scalerErr error
			scaler, scalerLogFile, scalerErr = m.prepareLosslessScaling(spec.LosslessScaling, spec.AppID, spec.LosslessScalingSetup)
			if scalerErr != nil {
				scalerState = "unavailable"
				log.Printf("native: Lossless Scaling unavailable: %v", scalerErr)
			} else {
				// Close any pre-existing instance before touching Settings.xml or launching,
				// because Lossless Scaling enforces single-instance and writes Settings.xml on exit.
				closeExistingLosslessScaling(3 * time.Second)
				if !spec.LosslessScalingSetup {
					if settingsPath, pathErr := losslessSettingsPath(); pathErr != nil {
						log.Printf("native: could not locate Lossless Scaling Settings.xml: %v", pathErr)
					} else {
						var prof LosslessScalingProfile
						if spec.LosslessScalingProfile != nil {
							prof = *spec.LosslessScalingProfile
						}
						if writeErr := writeYuiLosslessProfile(settingsPath, filepath.Base(spec.Executable), prof); writeErr != nil {
							log.Printf("native: could not write Lossless Scaling profile: %v", writeErr)
						} else {
							scalerProfilePath = settingsPath
						}
					}
				}
			}
		}
	}

	m.mu.Lock()
	if err == nil && s.stopRequested {
		m.cur = nil
		m.status.State = StateExited
		m.status.EndedAt = m.now()
		st := m.statusLocked()
		m.mu.Unlock()
		closeQuietly(logFile)
		closeQuietly(scalerLogFile)
		if scalerProfilePath != "" {
			_ = clearYuiLosslessProfile(scalerProfilePath)
		}
		close(s.done)
		m.publish()
		return st, nil
	}
	var startedScaler *exec.Cmd
	var startedScalerDone chan struct{}
	if err == nil {
		s.info.Assets = appendUnique(s.info.Assets, assets...)
		s.focus = m.cfg.Focus.Capture()
		// Start Lossless Scaling before the emulator in automated mode so it is
		// listening for AutoScale as soon as the emulator window appears.
		if scaler != nil && !spec.LosslessScalingSetup {
			if startErr := scaler.Start(); startErr != nil {
				scalerState = "start_failed"
				log.Printf("native: could not start Lossless Scaling: %v", startErr)
				closeQuietly(scalerLogFile)
				scalerLogFile = nil
				if scalerProfilePath != "" {
					_ = clearYuiLosslessProfile(scalerProfilePath)
					scalerProfilePath = ""
				}
			} else {
				scalerState = "running"
				startedScaler = scaler
				startedScalerDone = make(chan struct{})
			}
		}
		err = cmd.Start()
	}
	if err != nil {
		log.Printf("native: launch %s failed: %v", spec.AppID, err)
		public := errors.New(publicError(err))
		m.cur = nil
		m.status.State = StateFailed
		m.status.Error = public.Error()
		m.status.EndedAt = m.now()
		st := m.statusLocked()
		m.mu.Unlock()
		if startedScaler != nil {
			go func() {
				_ = startedScaler.Wait()
				close(startedScalerDone)
			}()
			stopScalerProcess(startedScaler, startedScalerDone, 3*time.Second)
		}
		closeQuietly(logFile)
		closeQuietly(scalerLogFile)
		if scalerProfilePath != "" {
			_ = clearYuiLosslessProfile(scalerProfilePath)
		}
		close(s.done)
		m.publish()
		return st, public
	}
	s.cmd = cmd
	if scaler != nil && spec.LosslessScalingSetup {
		if startErr := scaler.Start(); startErr != nil {
			scalerState = "start_failed"
			log.Printf("native: could not start Lossless Scaling: %v", startErr)
			closeQuietly(scalerLogFile)
			scalerLogFile = nil
		} else {
			scalerState = "running"
			startedScaler = scaler
			startedScalerDone = make(chan struct{})
		}
	}
	if startedScaler != nil {
		s.scaler = startedScaler
		s.scalerPID = startedScaler.Process.Pid
		s.scalerDone = startedScalerDone
		s.scalerLogFile = scalerLogFile
		s.scalerProfilePath = scalerProfilePath
		if !spec.LosslessScalingSetup && spec.Window != nil {
			s.borders = m.cfg.Borders.Start(s.scalerPID)
			if m.overlay {
				s.borders.SetVisible(false)
			}
		}
		go func(sc *exec.Cmd, done chan struct{}) {
			_ = sc.Wait()
			m.mu.Lock()
			report := m.cur == s && m.status.State == StateRunning && m.status.LosslessScaling == "running"
			if report {
				m.status.LosslessScaling = "exited"
			}
			borders := s.borders
			if report {
				s.borders = nil
			}
			m.mu.Unlock()
			close(done)
			if report {
				if borders != nil {
					borders.Close()
				}
				m.publish()
			}
		}(startedScaler, startedScalerDone)
		if !spec.LosslessScalingSetup {
			go minimizeScalerQuietly(s.scalerPID, s.focusStop)
		}
	} else {
		closeQuietly(scalerLogFile)
		if scalerProfilePath != "" {
			_ = clearYuiLosslessProfile(scalerProfilePath)
		}
	}
	s.skipFocusHold = spec.LosslessScaling != "" && spec.LosslessScalingSetup
	s.logFile = logFile
	s.info.PID = cmd.Process.Pid
	m.status.State = StateRunning
	m.status.LosslessScaling = scalerState
	m.status.StartedAt = m.now()
	info := s.info
	info.Assets = append([]string(nil), s.info.Assets...)
	info.Surfaces = append([]SurfaceSpec(nil), s.info.Surfaces...)
	observers := m.observerList()
	st := m.statusLocked()
	m.mu.Unlock()

	for _, o := range observers {
		o.SessionStarted(info)
	}
	m.publish()
	go func() {
		m.cfg.Focus.Give(info.PID, s.skip, s.focusStop)
		// Keep the game in front, or, when someone is calibrating against
		// the page, lift the page over the new game.
		m.applyOverlay(s, false)
	}()
	if spec.Window != nil {
		window := *spec.Window
		window.skip = s.skip
		go m.cfg.Placer.Place(info.PID, window, s.focusStop, func(r Rect, screen Screen) {
			s.windowMu.Lock()
			defer s.windowMu.Unlock()
			if s.windowEnded {
				return
			}
			s.windowScreen = screen
			m.mu.Lock()
			borders := s.borders
			m.mu.Unlock()
			if borders != nil {
				borders.Update(r, screen)
			}
			m.emitWindow(WindowEvent{AppID: info.AppID, Rect: &r, Screen: screen})
		})
	}
	go m.watch(s, info)
	return st, nil
}

func (m *Manager) emitWindow(ev WindowEvent) {
	if m.cfg.OnWindow != nil {
		m.cfg.OnWindow(ev)
	}
}

// watch is the watchdog: it waits for the process and reports how it ended.
func (m *Manager) watch(s *session, info Info) {
	waitErr := s.cmd.Wait()
	close(s.focusStop)
	m.mu.Lock()
	if m.status.LosslessScaling == "running" {
		m.status.LosslessScaling = "stopped"
	}
	borders := s.borders
	s.borders = nil
	m.mu.Unlock()
	if borders != nil {
		borders.Close()
	}
	if s.scaler != nil {
		stopScalerProcess(s.scaler, s.scalerDone, 3*time.Second)
	}
	closeQuietly(s.scalerLogFile)
	if s.scalerProfilePath != "" {
		if err := clearYuiLosslessProfile(s.scalerProfilePath); err != nil {
			log.Printf("native: could not remove Lossless Scaling profile: %v", err)
		}
	}
	m.focusMu.Lock()
	m.releaseHold(s)
	m.focusMu.Unlock()
	s.windowMu.Lock()
	s.windowEnded = true
	m.emitWindow(WindowEvent{AppID: info.AppID, Rect: nil, Screen: s.windowScreen})
	s.windowMu.Unlock()
	code := -1
	if s.cmd.ProcessState != nil {
		code = s.cmd.ProcessState.ExitCode()
	}

	m.mu.Lock()
	m.status.EndedAt = m.now()
	m.status.ExitCode = &code
	switch {
	case s.stopRequested || (waitErr == nil && code == 0):
		m.status.State = StateExited
	default:
		m.status.State = StateCrashed
		if code >= 0 {
			m.status.Error = fmt.Sprintf("exited with code %d", code)
		} else {
			m.status.Error = "terminated unexpectedly"
		}
	}
	final := m.statusLocked()
	observers := m.observerList()
	m.mu.Unlock()

	closeQuietly(s.logFile)
	m.cfg.Focus.Restore(s.focus)
	for _, o := range observers {
		o.SessionEnded(info, final)
	}
	// Zip the saves before the session releases the data directory; the
	// upload continues in the background and never delays the next launch.
	if s.saves != nil {
		m.backupAfterExit(*s.saves)
	}

	m.mu.Lock()
	if m.cur == s {
		m.cur = nil
	}
	m.mu.Unlock()
	close(s.done)
	m.publish()
}

// Stop ends the active session: a graceful request (SIGTERM, or WM_CLOSE on
// Windows), then a kill after StopGrace. force kills immediately. appID, when
// set, must own the session. Stopping with nothing active is not an error.
func (m *Manager) Stop(appID string, force bool) (Status, error) {
	m.mu.Lock()
	s := m.cur
	if s == nil {
		st := m.statusLocked()
		m.mu.Unlock()
		return st, nil
	}
	if appID != "" && s.info.AppID != appID {
		st := m.statusLocked()
		m.mu.Unlock()
		return st, ErrNotOwner
	}
	first := !s.stopRequested
	s.stopRequested = true
	if m.status.State == StateRunning {
		m.status.State = StateStopping
	}
	cmd := s.cmd
	m.mu.Unlock()
	if first {
		m.publish()
	}

	if cmd == nil {
		// Still preparing: Launch sees stopRequested and does not start.
		select {
		case <-s.done:
		case <-time.After(m.cfg.StopGrace):
		}
		return m.Status(), nil
	}

	graceful := false
	if !force && first {
		graceful = terminate(cmd.Process)
	}
	if graceful {
		select {
		case <-s.done:
			return m.Status(), nil
		case <-time.After(m.cfg.StopGrace):
		}
	}
	_ = cmd.Process.Kill()
	select {
	case <-s.done:
	case <-time.After(10 * time.Second):
		log.Printf("native: session %s did not exit after kill", s.info.ID)
	}
	return m.Status(), nil
}

// Runtimes returns the runtime extractor, so other services can mount an
// extracted runtime asset without extracting it a second time.
func (m *Manager) Runtimes() *Runtimes { return m.runtimes }

// Close stops any session. Called on controller shutdown.
func (m *Manager) Close() {
	_, _ = m.Stop("", false)
	m.waitSaves(15 * time.Second)
}

func (m *Manager) prepareLosslessScaling(id, appID string, setup bool) (*exec.Cmd, *os.File, error) {
	asset, ok := m.cfg.Assets.Asset(id)
	if !ok {
		return nil, nil, ErrAssetNotReady
	}
	name, _ := runtimeNameVersion(asset)
	if name != "lossless-scaling" {
		return nil, nil, errors.New("expected a lossless-scaling runtime")
	}
	dir, err := m.runtimes.Dir(asset)
	if err != nil {
		return nil, nil, err
	}
	for _, required := range []string{"LosslessScaling.exe", "Lossless.dll"} {
		p := filepath.Join(dir, required)
		if info, err := os.Stat(p); err != nil || !info.Mode().IsRegular() {
			return nil, nil, fmt.Errorf("%s is not at the archive root", required)
		}
	}
	exe := filepath.Join(dir, "LosslessScaling.exe")
	var args []string
	if !setup {
		args = []string{"-StartMinimized"}
	}
	cmd := m.cfg.Command(exe, args)
	cmd.Dir = dir
	var logFile *os.File
	if m.cfg.LogDir != "" && appID != "" {
		if err := os.MkdirAll(m.cfg.LogDir, 0o755); err == nil {
			if f, err := os.OpenFile(filepath.Join(m.cfg.LogDir, appID+"-lossless-scaling.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644); err == nil {
				logFile = f
				cmd.Stdout = f
				cmd.Stderr = f
			}
		}
	}
	return cmd, logFile, nil
}

func (m *Manager) prepare(spec Spec, pads VirtualPadResolver, saves *saveTarget) (*exec.Cmd, *os.File, []string, error) {
	if m.cfg.Assets == nil {
		return nil, nil, nil, userErrorf("assets are not available")
	}
	runtimeAsset, ok := m.cfg.Assets.Asset(spec.Runtime)
	if !ok {
		return nil, nil, nil, userErrorf("runtime asset is not available on this kiosk")
	}
	dir, err := m.runtimes.Dir(runtimeAsset)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("prepare runtime: %w", err)
	}
	dataDir := filepath.Join(m.cfg.DataDir, spec.Scope, spec.AppID)
	if err := os.MkdirAll(dataDir, 0o755); err != nil {
		return nil, nil, nil, fmt.Errorf("data directory: %w", err)
	}
	exeRel, _ := safeRelPath(spec.Executable)
	exeRoot := dir
	if spec.Install == InstallPrivate {
		if exeRoot, err = installPrivate(dir, dataDir, spec.Runtime); err != nil {
			return nil, nil, nil, fmt.Errorf("install runtime: %w", err)
		}
		// "runtime/<file>" and "<file>" both name a file in the install.
		exeRel = strings.TrimPrefix(exeRel, privateDirName+"/")
	}
	exe := filepath.Join(exeRoot, filepath.FromSlash(exeRel))
	if info, err := os.Stat(exe); err != nil || !info.Mode().IsRegular() {
		return nil, nil, nil, userErrorf("executable %q not found in the runtime", spec.Executable)
	}
	for _, archive := range spec.Archives {
		rel, _ := safeRelPath(archive.Path)
		dst := filepath.Join(dataDir, rel)
		if archive.Asset == "" {
			if _, err := readInstallManifest(dst); err == nil {
				if err := placeTree("", dst, "", nil); err != nil {
					return nil, nil, nil, fmt.Errorf("clear archive: %w", err)
				}
			}
			continue
		}
		asset, ok := m.cfg.Assets.Asset(archive.Asset)
		if !ok {
			return nil, nil, nil, userErrorf("archive asset is not available on this kiosk")
		}
		src, err := m.runtimes.Dir(asset)
		if err != nil {
			return nil, nil, nil, fmt.Errorf("prepare archive: %w", err)
		}
		if err := placeTree(src, dst, archive.Asset, archive.Folders); err != nil {
			return nil, nil, nil, fmt.Errorf("place archive: %w", err)
		}
	}
	if saves != nil {
		// Never fails the launch; the outcome is in Status.Saves.
		m.restoreBeforeLaunch(*saves)
	}
	var used []string
	env := TemplateEnv{
		DataDir: dataDir,
		Asset: func(id string) (string, error) {
			a, ok := m.cfg.Assets.Asset(id)
			if !ok {
				return "", ErrAssetNotReady
			}
			used = appendUnique(used, id)
			return a.Path, nil
		},
		VirtualPad: func(n int) (string, error) {
			return pads.VirtualPad(spec.AppID, n)
		},
		SystemPad: func() (string, error) {
			if sys, ok := pads.(SystemPadResolver); ok {
				return sys.SystemPad(spec.AppID)
			}
			return "", ErrVirtualPadsNotAttached
		},
	}
	args := make([]string, len(spec.Args))
	for i, arg := range spec.Args {
		if args[i], err = Render(arg, env); err != nil {
			return nil, nil, nil, err
		}
	}
	for _, file := range spec.Files {
		content, err := Render(file.Content, env)
		if err != nil {
			return nil, nil, nil, fmt.Errorf("%s: %w", file.Path, err)
		}
		rel, _ := safeRelPath(file.Path)
		if err := writeFileAtomic(filepath.Join(dataDir, rel), []byte(content)); err != nil {
			return nil, nil, nil, fmt.Errorf("write %s: %w", file.Path, err)
		}
	}

	var logFile *os.File
	if m.cfg.LogDir != "" {
		if err := os.MkdirAll(m.cfg.LogDir, 0o755); err == nil {
			logFile, _ = os.OpenFile(filepath.Join(m.cfg.LogDir, spec.AppID+".log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644)
		}
	}
	cmd := m.cfg.Command(exe, args)
	if cmd.Dir == "" {
		cmd.Dir = filepath.Dir(exe)
	}
	if logFile != nil {
		cmd.Stdout = logFile
		cmd.Stderr = logFile
	}
	return cmd, logFile, used, nil
}

func writeFileAtomic(target string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(target), ".yui-config-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		os.Remove(name)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(name)
		return err
	}
	if err := os.Rename(name, target); err != nil {
		os.Remove(name)
		return err
	}
	return nil
}

// Spec limits.
const (
	maxArgs        = 256
	maxArgBytes    = 32 << 10
	maxFiles       = 64
	maxFileBytes   = 1 << 20
	maxArchives    = 4
	maxVirtualPads = MaxVirtualPad + 1
)

var appIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{1,126}[a-z0-9_-]$`)

func normalizeSpec(spec *Spec) error {
	if !appIDPattern.MatchString(spec.AppID) {
		return userErrorf("invalid app id")
	}
	if spec.Scope == "" {
		spec.Scope = "local"
	}
	if !segmentPattern.MatchString(spec.Scope) {
		return userErrorf("invalid data scope")
	}
	if !assetIDPattern.MatchString(spec.Runtime) {
		return userErrorf("runtime must be a runtime asset id")
	}
	if spec.LosslessScaling != "" && !assetIDPattern.MatchString(spec.LosslessScaling) {
		return userErrorf("lossless_scaling must be a runtime asset id")
	}
	if err := normalizeLosslessProfile(spec.LosslessScalingProfile); err != nil {
		return err
	}
	if rel, err := safeRelPath(spec.Executable); err != nil || rel == "" {
		return userErrorf("executable must be a relative path inside the runtime")
	}
	if len(spec.Args) > maxArgs {
		return userErrorf("too many arguments")
	}
	for _, arg := range spec.Args {
		if len(arg) > maxArgBytes {
			return userErrorf("argument too long")
		}
	}
	if len(spec.Files) > maxFiles {
		return userErrorf("too many config files")
	}
	seen := map[string]bool{}
	for _, file := range spec.Files {
		rel, err := safeRelPath(file.Path)
		if err != nil || rel == "" {
			return userErrorf("config file path %q must be relative to the data directory", file.Path)
		}
		if seen[rel] {
			return userErrorf("config file %q listed twice", file.Path)
		}
		seen[rel] = true
		if len(file.Content) > maxFileBytes {
			return userErrorf("config file %q is too large", file.Path)
		}
	}
	if len(spec.VirtualPads) > maxVirtualPads {
		return userErrorf("too many virtual pads")
	}
	pads := make([]int, 0, len(spec.VirtualPads))
	for _, n := range spec.VirtualPads {
		if n < 0 || n > MaxVirtualPad {
			return userErrorf("virtual pad must be 0-%d", MaxVirtualPad)
		}
		pads = appendUniqueInt(pads, n)
	}
	spec.VirtualPads = pads
	saves, err := normalizeSaves(spec.Saves)
	if err != nil {
		return err
	}
	spec.Saves = saves
	if err := normalizeWindow(spec.Window); err != nil {
		return err
	}
	switch spec.Install {
	case "":
		spec.Install = InstallShared
	case InstallShared, InstallPrivate:
	default:
		return userErrorf("install must be %q or %q", InstallShared, InstallPrivate)
	}
	if len(spec.Archives) > maxArchives {
		return userErrorf("at most %d archives", maxArchives)
	}
	folders := map[string]bool{}
	for i, archive := range spec.Archives {
		if archive.Asset != "" && !assetIDPattern.MatchString(archive.Asset) {
			return userErrorf("archive asset must be a runtime asset id")
		}
		rel, err := safeRelPath(archive.Path)
		if err != nil || rel == "" || strings.EqualFold(strings.TrimRight(rel, ". "), privateDirName) {
			return userErrorf("archive path %q must be a folder inside the data directory, other than runtime", archive.Path)
		}
		key := strings.ToLower(rel)
		if folders[key] {
			return userErrorf("archive path %q listed twice", archive.Path)
		}
		folders[key] = true
		if len(archive.Folders) > 32 || (archive.Asset == "" && len(archive.Folders) != 0) {
			return userErrorf("invalid archive folder selection")
		}
		if archive.Folders != nil {
			spec.Archives[i].Folders = make([]string, len(archive.Folders))
		}
		for j, folder := range archive.Folders {
			subdir, err := safeRelPath(folder)
			if err != nil || subdir == "" {
				return userErrorf("archive source must be a relative folder")
			}
			spec.Archives[i].Folders[j] = subdir
		}
	}
	if err := normalizeSurfaces(spec.Surfaces); err != nil {
		return err
	}
	switch spec.Audio {
	case "":
		spec.Audio = AudioNone
	case AudioNone, AudioSpeaker:
	default:
		return userErrorf("audio must be %q or %q", AudioNone, AudioSpeaker)
	}
	return nil
}

// userError messages are written for apps and contain no paths.
type userError struct{ msg string }

func (e *userError) Error() string { return e.msg }

func userErrorf(format string, args ...any) error {
	return &userError{msg: fmt.Sprintf(format, args...)}
}

// publicError strips filesystem paths from err for the bridge. The full
// error is logged by the caller.
func publicError(err error) string {
	var pathErr *fs.PathError
	if errors.As(err, &pathErr) {
		return pathErr.Op + ": " + pathErr.Err.Error()
	}
	var linkErr *os.LinkError
	if errors.As(err, &linkErr) {
		return linkErr.Op + ": " + linkErr.Err.Error()
	}
	var execErr *exec.Error
	if errors.As(err, &execErr) {
		return "could not start the executable: " + execErr.Err.Error()
	}
	return err.Error()
}

func newSessionID() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return fmt.Sprintf("s%d", time.Now().UnixNano())
	}
	return hex.EncodeToString(b[:])
}

func appendUnique(list []string, items ...string) []string {
	for _, item := range items {
		found := false
		for _, existing := range list {
			if existing == item {
				found = true
				break
			}
		}
		if !found {
			list = append(list, item)
		}
	}
	return list
}

func appendUniqueInt(list []int, n int) []int {
	for _, existing := range list {
		if existing == n {
			return list
		}
	}
	return append(list, n)
}

func closeQuietly(f *os.File) {
	if f != nil {
		_ = f.Close()
	}
}

// Surface limits (plan contract C7).
const (
	maxSurfaces     = 2
	maxSurfaceTitle = 200
	minSurfaceW     = 160
	maxSurfaceW     = 1920
	minSurfaceH     = 120
	maxSurfaceH     = 1080
)

var surfaceIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,31}$`)

func normalizeSurfaces(list []SurfaceSpec) error {
	if len(list) > maxSurfaces {
		return userErrorf("at most %d surfaces", maxSurfaces)
	}
	seen := map[string]bool{}
	for _, sf := range list {
		if !surfaceIDPattern.MatchString(sf.ID) {
			return userErrorf("invalid surface id %q", sf.ID)
		}
		if seen[sf.ID] {
			return userErrorf("surface %q listed twice", sf.ID)
		}
		seen[sf.ID] = true
		if sf.Title == "" || len(sf.Title) > maxSurfaceTitle {
			return userErrorf("surface %q: title must be 1-%d characters", sf.ID, maxSurfaceTitle)
		}
		if _, err := regexp.Compile(sf.Title); err != nil {
			return userErrorf("surface %q: title is not a valid pattern", sf.ID)
		}
		if sf.Width != 0 && (sf.Width < minSurfaceW || sf.Width > maxSurfaceW || sf.Width%2 != 0) {
			return userErrorf("surface %q: width must be an even number %d-%d", sf.ID, minSurfaceW, maxSurfaceW)
		}
		if sf.Height != 0 && (sf.Height < minSurfaceH || sf.Height > maxSurfaceH || sf.Height%2 != 0) {
			return userErrorf("surface %q: height must be an even number %d-%d", sf.ID, minSurfaceH, maxSurfaceH)
		}
	}
	return nil
}

// surfaceTitlePatterns compiles the titles of validated surfaces.
func surfaceTitlePatterns(list []SurfaceSpec) []*regexp.Regexp {
	var out []*regexp.Regexp
	for _, sf := range list {
		if re, err := regexp.Compile(sf.Title); err == nil {
			out = append(out, re)
		}
	}
	return out
}
