//go:build windows

package native

import (
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	wsExTopmost    = 0x00000008
	wsExToolWindow = 0x00000080
	wsExAppWindow  = 0x00040000
	wsExNoActivate = 0x08000000

	swHide           = 0
	swShowNoActivate = 4

	swpNoSize = 0x0001
	swpNoMove = 0x0002

	gwHwndPrev = 3

	dwmwaWindowCornerPreference = 33
	dwmwcpDoNotRound            = 1

	borderPollFast   = 100 * time.Millisecond
	borderPollSteady = 250 * time.Millisecond
)

var (
	hwndTopmost               = ^uintptr(0) // (HWND)-1
	dwmapi                    = windows.NewLazySystemDLL("dwmapi.dll")
	procDwmSetWindowAttribute = dwmapi.NewProc("DwmSetWindowAttribute")
)

func (h SystemBorderHost) Start(scalerPID int) BorderSession {
	if h.ChromePath == nil || h.BarURL == nil || h.ProfileDir == "" {
		return noBorderSession{}
	}
	s := &winBorderSession{
		host:      h,
		scalerPID: scalerPID,
		visible:   true,
		wakeCh:    make(chan struct{}, 1),
		stopCh:    make(chan struct{}),
		doneCh:    make(chan struct{}),
		job:       createKillOnCloseJob(),
	}
	go s.run()
	return s
}

type borderStrip struct {
	pos      string // "top" or "bottom"
	title    string // "Yui Bar Top" or "Yui Bar Bottom"
	cmd      *exec.Cmd
	pid      int
	hwnd     windows.HWND
	rect     Rect
	launched bool
}

type winBorderSession struct {
	host      SystemBorderHost
	scalerPID int

	mu        sync.Mutex
	want      BorderRects
	visible   bool
	closed    bool
	job       windows.Handle
	closeOnce sync.Once
	wakeCh    chan struct{}
	stopCh    chan struct{}
	doneCh    chan struct{}

	// Owned exclusively by run() so all Win32 HWND calls happen on the
	// DPI-aware locked OS thread with no concurrent access.
	top    *borderStrip
	bottom *borderStrip
}

func (s *winBorderSession) wake() {
	select {
	case s.wakeCh <- struct{}{}:
	default:
	}
}

func (s *winBorderSession) Update(game Rect, screen Screen) {
	rects := ComputeBorderRects(game, screen)
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.want = rects
	s.mu.Unlock()
	s.wake()
}

func (s *winBorderSession) SetVisible(visible bool) {
	s.mu.Lock()
	if s.closed || s.visible == visible {
		s.mu.Unlock()
		return
	}
	s.visible = visible
	s.mu.Unlock()
	s.wake()
}

func (s *winBorderSession) Close() {
	s.closeOnce.Do(func() {
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
		close(s.stopCh)
		<-s.doneCh
	})
}

func (s *winBorderSession) run() {
	defer close(s.doneCh)
	defer s.cleanup()

	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if procSetThreadDpiAwarenessContext.Find() == nil {
		if prev, _, _ := procSetThreadDpiAwarenessContext.Call(dpiPerMonitorAwareV2); prev != 0 {
			defer procSetThreadDpiAwarenessContext.Call(prev)
		}
	}

	ticker := time.NewTicker(borderPollFast)
	defer ticker.Stop()
	steady := false

	for {
		select {
		case <-s.stopCh:
			return
		case <-s.wakeCh:
		case <-ticker.C:
		}

		s.mu.Lock()
		want := s.want
		visible := s.visible
		s.mu.Unlock()

		topReady := s.reconcileStrip(&s.top, "top", "Yui Bar Top", want.Top, visible)
		bottomReady := s.reconcileStrip(&s.bottom, "bottom", "Yui Bar Bottom", want.Bottom, visible)

		if !steady && want.Any() && (want.Top == nil || topReady) && (want.Bottom == nil || bottomReady) {
			ticker.Reset(borderPollSteady)
			steady = true
		}
	}
}

func (s *winBorderSession) reconcileStrip(slot **borderStrip, pos, title string, wantRect *Rect, visible bool) bool {
	strip := *slot

	if wantRect == nil {
		if strip != nil {
			closeBorderStrip(strip)
			*slot = nil
		}
		return false
	}

	if strip == nil {
		launched := s.launchStrip(pos, title, *wantRect)
		if launched == nil {
			return false
		}
		*slot = launched
		strip = launched
	}
	strip.rect = *wantRect

	if strip.hwnd == 0 || !windows.IsWindow(strip.hwnd) {
		strip.hwnd = findBorderWindow(strip.pid, strip.title)
		if strip.hwnd == 0 {
			return false
		}
	}

	if !visible {
		if windows.IsWindowVisible(strip.hwnd) {
			procShowWindow.Call(uintptr(strip.hwnd), swHide)
		}
		return true
	}

	wasHidden := !windows.IsWindowVisible(strip.hwnd)
	if wasHidden {
		procShowWindow.Call(uintptr(strip.hwnd), swShowNoActivate)
	}
	needLift := wasHidden || isCoveredByPID(strip.hwnd, s.scalerPID)
	placeBorderHWND(strip.hwnd, *wantRect, needLift)
	return true
}

func (s *winBorderSession) launchStrip(pos, title string, r Rect) *borderStrip {
	chrome := strings.TrimSpace(s.host.ChromePath())
	if chrome == "" {
		return nil
	}
	barURL := s.host.BarURL(pos)
	if barURL == "" {
		return nil
	}
	profileDir := filepath.Join(s.host.ProfileDir, pos)
	if err := os.MkdirAll(profileDir, 0o755); err != nil {
		log.Printf("native: border %s profile dir: %v", pos, err)
		return nil
	}
	args := []string{
		"--app=" + barURL,
		"--user-data-dir=" + profileDir,
		fmt.Sprintf("--window-position=%d,%d", r.X, r.Y),
		fmt.Sprintf("--window-size=%d,%d", r.W, r.H),
		"--no-first-run",
		"--no-default-browser-check",
		"--disable-extensions",
		"--disable-background-networking",
		"--disable-sync",
		"--disable-component-update",
		"--disable-session-crashed-bubble",
		"--hide-crash-restore-bubble",
		"--disable-features=Translate",
		"--autoplay-policy=no-user-gesture-required",
	}
	cmd := exec.Command(chrome, args...)
	if err := cmd.Start(); err != nil {
		log.Printf("native: border %s chrome start failed: %v", pos, err)
		return nil
	}
	if s.job != 0 {
		if h, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, uint32(cmd.Process.Pid)); err == nil {
			_ = windows.AssignProcessToJobObject(s.job, h)
			windows.CloseHandle(h)
		}
	}
	go func() { _ = cmd.Wait() }()
	return &borderStrip{
		pos:      pos,
		title:    title,
		cmd:      cmd,
		pid:      cmd.Process.Pid,
		rect:     r,
		launched: true,
	}
}

func (s *winBorderSession) cleanup() {
	s.mu.Lock()
	top, bottom := s.top, s.bottom
	s.top, s.bottom = nil, nil
	job := s.job
	s.job = 0
	s.mu.Unlock()

	if top != nil {
		closeBorderStrip(top)
	}
	if bottom != nil {
		closeBorderStrip(bottom)
	}
	if job != 0 {
		windows.CloseHandle(job)
	}
}

func closeBorderStrip(strip *borderStrip) {
	if strip == nil {
		return
	}
	if strip.hwnd != 0 && windows.IsWindow(strip.hwnd) {
		procPostMessageW.Call(uintptr(strip.hwnd), wmClose, 0, 0)
	}
	if strip.pid > 0 {
		postCloseAll(strip.pid)
	}
	if strip.cmd != nil && strip.cmd.Process != nil {
		h, err := windows.OpenProcess(windows.SYNCHRONIZE|windows.PROCESS_TERMINATE, false, uint32(strip.pid))
		if err == nil {
			if st, _ := windows.WaitForSingleObject(h, 2000); st != windows.WAIT_OBJECT_0 {
				_ = windows.TerminateProcess(h, 1)
			}
			windows.CloseHandle(h)
		}
	}
}

// placeBorderHWND enforces borderless WS_EX_TOPMOST | WS_EX_NOACTIVATE |
// WS_EX_TOOLWINDOW styling and exact physical pixel geometry without
// activating the window or stealing focus from the game.
func placeBorderHWND(hwnd windows.HWND, want Rect, liftTopmost bool) {
	style := getLong(hwnd, gwlStyle)
	ex := getLong(hwnd, gwlExStyle)
	wantStyle := (style &^ styleStrip) | wsPopup | wsVisible
	wantEx := (ex &^ (exStyleStrip | wsExAppWindow)) | wsExTopmost | wsExNoActivate | wsExToolWindow
	framed := wantStyle != style || wantEx != ex
	if framed {
		setLong(hwnd, gwlStyle, wantStyle)
		setLong(hwnd, gwlExStyle, wantEx)
		if procDwmSetWindowAttribute.Find() == nil {
			pref := uint32(dwmwcpDoNotRound)
			procDwmSetWindowAttribute.Call(uintptr(hwnd), dwmwaWindowCornerPreference, uintptr(unsafe.Pointer(&pref)), unsafe.Sizeof(pref))
		}
	}

	var cur winRect
	procGetWindowRect.Call(uintptr(hwnd), uintptr(unsafe.Pointer(&cur)))
	moved := int(cur.Left) != want.X || int(cur.Top) != want.Y ||
		int(cur.Right-cur.Left) != want.W || int(cur.Bottom-cur.Top) != want.H

	if framed || moved || liftTopmost {
		flags := uintptr(swpNoActivate | swpShowWindow)
		if framed {
			flags |= swpFrameChanged
		}
		if !moved && !framed {
			flags |= swpNoMove | swpNoSize
		}
		procSetWindowPos.Call(uintptr(hwnd), hwndTopmost, uintptr(want.X), uintptr(want.Y), uintptr(want.W), uintptr(want.H), flags)
	}
}

// isCoveredByPID reports whether any visible window belonging to pid sits
// above hwnd in the Win32 Z-order (e.g. Lossless Scaling's fullscreen overlay).
func isCoveredByPID(hwnd windows.HWND, pid int) bool {
	if pid <= 0 || hwnd == 0 {
		return false
	}
	cur := hwnd
	for steps := 0; steps < 64; steps++ {
		prev, _, _ := procGetWindow.Call(uintptr(cur), gwHwndPrev)
		if prev == 0 {
			return false
		}
		cur = windows.HWND(prev)
		if !windows.IsWindowVisible(cur) {
			continue
		}
		if windowPID(cur) == pid {
			return true
		}
	}
	return false
}

var (
	borderTitleMu    sync.Mutex
	borderTitleWant  string
	borderTitleFound windows.HWND
	borderTitleCB    = windows.NewCallback(func(hwnd windows.HWND, _ uintptr) uintptr {
		if !windows.IsWindowVisible(hwnd) {
			return 1
		}
		if owner, _, _ := procGetWindow.Call(uintptr(hwnd), gwOwner); owner != 0 {
			return 1
		}
		if strings.EqualFold(strings.TrimSpace(windowTitle(hwnd)), borderTitleWant) {
			borderTitleFound = hwnd
			return 0 // stop enumeration
		}
		return 1
	})
)

func findBorderWindow(pid int, title string) windows.HWND {
	for _, hwnd := range topWindows(pid) {
		if t := strings.TrimSpace(windowTitle(hwnd)); title == "" || strings.EqualFold(t, title) {
			return hwnd
		}
	}
	if wins := topWindows(pid); len(wins) > 0 {
		return wins[0]
	}
	if title == "" {
		return 0
	}
	borderTitleMu.Lock()
	defer borderTitleMu.Unlock()
	borderTitleWant = title
	borderTitleFound = 0
	_ = windows.EnumWindows(borderTitleCB, nil)
	return borderTitleFound
}

func createKillOnCloseJob() windows.Handle {
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return 0
	}
	var info windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	info.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	_, err = windows.SetInformationJobObject(
		job,
		windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&info)),
		uint32(unsafe.Sizeof(info)),
	)
	if err != nil {
		windows.CloseHandle(job)
		return 0
	}
	return job
}
