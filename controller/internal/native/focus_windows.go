//go:build windows

package native

import (
	"os"
	"regexp"
	"runtime"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	user32                  = windows.NewLazySystemDLL("user32.dll")
	procSetForegroundWindow = user32.NewProc("SetForegroundWindow")
	procBringWindowToTop    = user32.NewProc("BringWindowToTop")
	procShowWindow          = user32.NewProc("ShowWindow")
	procIsIconic            = user32.NewProc("IsIconic")
	procGetWindow           = user32.NewProc("GetWindow")
	procPostMessageW        = user32.NewProc("PostMessageW")
	procAttachThreadInput   = user32.NewProc("AttachThreadInput")
	procKeybdEvent          = user32.NewProc("keybd_event")
	procGetWindowTextW      = user32.NewProc("GetWindowTextW")
	procGetAsyncKeyState    = user32.NewProc("GetAsyncKeyState")
)

const (
	gwOwner        = 4
	swRestore      = 9
	wmClose        = 0x0010
	vkMenu         = 0x12
	vkLButton      = 0x01
	keyeventfKeyUp = 0x0002

	focusPoll    = 250 * time.Millisecond
	focusTimeout = 20 * time.Second

	// holdPoll is how often Hold checks the foreground window; holdGrace is
	// how long focus may stay elsewhere (after any press is released) before
	// the game takes it back, so a tap on a bar button still lands.
	holdPoll  = 300 * time.Millisecond
	holdGrace = 900 * time.Millisecond
)

// windowSearch is shared by the single EnumWindows callback below.
// windows.NewCallback slots are limited, so the callback is created once
// and searches run one at a time.
var (
	windowSearchMu  sync.Mutex
	windowSearchPID uint32
	windowSearchOut []windows.HWND
	enumCallback    = windows.NewCallback(func(hwnd windows.HWND, _ uintptr) uintptr {
		var pid uint32
		if _, err := windows.GetWindowThreadProcessId(hwnd, &pid); err != nil || pid != windowSearchPID {
			return 1
		}
		if !windows.IsWindowVisible(hwnd) {
			return 1
		}
		if owner, _, _ := procGetWindow.Call(uintptr(hwnd), gwOwner); owner != 0 {
			return 1
		}
		windowSearchOut = append(windowSearchOut, hwnd)
		return 1
	})
)

// topWindows returns the visible, unowned top-level windows of pid.
func topWindows(pid int) []windows.HWND {
	if pid <= 0 {
		return nil
	}
	windowSearchMu.Lock()
	defer windowSearchMu.Unlock()
	windowSearchPID = uint32(pid)
	windowSearchOut = nil
	_ = windows.EnumWindows(enumCallback, nil)
	out := windowSearchOut
	windowSearchOut = nil
	return out
}

func windowPID(hwnd windows.HWND) int {
	var pid uint32
	if _, err := windows.GetWindowThreadProcessId(hwnd, &pid); err != nil {
		return 0
	}
	return int(pid)
}

// bringToFront works around the foreground lock: the controller is a
// background process, so a plain SetForegroundWindow is usually refused.
// It first attaches to the foreground thread's input, then falls back to a
// synthetic Alt tap, which Windows treats as user input.
func bringToFront(hwnd windows.HWND) bool {
	if hwnd == 0 || !windows.IsWindow(hwnd) {
		return false
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	if iconic, _, _ := procIsIconic.Call(uintptr(hwnd)); iconic != 0 {
		procShowWindow.Call(uintptr(hwnd), swRestore)
	}
	if windows.GetForegroundWindow() == hwnd {
		return true
	}

	fg := windows.GetForegroundWindow()
	current := windows.GetCurrentThreadId()
	var fgThread uint32
	if fg != 0 {
		fgThread, _ = windows.GetWindowThreadProcessId(fg, nil)
	}
	attached := false
	if fgThread != 0 && fgThread != current {
		r, _, _ := procAttachThreadInput.Call(uintptr(current), uintptr(fgThread), 1)
		attached = r != 0
	}
	procBringWindowToTop.Call(uintptr(hwnd))
	procSetForegroundWindow.Call(uintptr(hwnd))
	if attached {
		procAttachThreadInput.Call(uintptr(current), uintptr(fgThread), 0)
	}
	if windows.GetForegroundWindow() == hwnd {
		return true
	}

	procKeybdEvent.Call(vkMenu, 0, 0, 0)
	procSetForegroundWindow.Call(uintptr(hwnd))
	procKeybdEvent.Call(vkMenu, 0, keyeventfKeyUp, 0)
	return windows.GetForegroundWindow() == hwnd
}

func (SystemFocus) Capture() FocusToken {
	return FocusToken(windows.GetForegroundWindow())
}

// windowTitle returns the window's title, "" when it has none.
func windowTitle(hwnd windows.HWND) string {
	buf := make([]uint16, 512)
	n, _, _ := procGetWindowTextW.Call(uintptr(hwnd), uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 {
		return ""
	}
	return windows.UTF16ToString(buf[:n])
}

// mainWindow returns pid's first top-level window that is not a surface.
func mainWindow(pid int, skip []*regexp.Regexp) (windows.HWND, bool) {
	var wins []titledWindow
	for _, hwnd := range topWindows(pid) {
		wins = append(wins, titledWindow{id: uintptr(hwnd), title: windowTitle(hwnd)})
	}
	w, ok := pickWindow(wins, skip)
	return windows.HWND(w.id), ok
}

func (SystemFocus) Give(pid int, skip []*regexp.Regexp, stop <-chan struct{}) {
	deadline := time.Now().Add(focusTimeout)
	ticker := time.NewTicker(focusPoll)
	defer ticker.Stop()
	for {
		if fg := windows.GetForegroundWindow(); fg != 0 && windowPID(fg) == pid && !titleSkipped(windowTitle(fg), skip) {
			return
		}
		if hwnd, ok := mainWindow(pid, skip); ok && bringToFront(hwnd) {
			return
		}
		if time.Now().After(deadline) {
			return
		}
		select {
		case <-stop:
			return
		case <-ticker.C:
		}
	}
}

// pointerDown reports whether the primary button is held (a touch counts:
// Windows reports it as the left button).
func pointerDown() bool {
	state, _, _ := procGetAsyncKeyState.Call(vkLButton)
	return state&0x8000 != 0
}

func (f SystemFocus) Hold(pid int, skip []*regexp.Regexp, stop, release <-chan struct{}) {
	f.HoldWithPeers(pid, nil, skip, stop, release)
}

func (SystemFocus) HoldWithPeers(pid int, peers []int, skip []*regexp.Regexp, stop, release <-chan struct{}) {
	ticker := time.NewTicker(holdPoll)
	defer ticker.Stop()
	var awaySince time.Time
	allowedPID := func(p int) bool {
		if p == pid {
			return true
		}
		for _, peer := range peers {
			if peer > 0 && p == peer {
				return true
			}
		}
		return false
	}
	for {
		select {
		case <-stop:
			return
		case <-release:
			return
		case <-ticker.C:
		}
		if fg := windows.GetForegroundWindow(); fg != 0 && allowedPID(windowPID(fg)) {
			awaySince = time.Time{}
			continue
		}
		now := time.Now()
		if awaySince.IsZero() || pointerDown() {
			// Focus just left, or someone is still pressing: wait.
			awaySince = now
			continue
		}
		if now.Sub(awaySince) < holdGrace {
			continue
		}
		if hwnd, ok := mainWindow(pid, skip); ok && bringToFront(hwnd) {
			awaySince = time.Time{}
		}
	}
}

func (f SystemFocus) Restore(token FocusToken) {
	if hwnd := windows.HWND(token); hwnd != 0 && windows.IsWindow(hwnd) && bringToFront(hwnd) {
		return
	}
	if f.FallbackPID == nil {
		return
	}
	if wins := topWindows(f.FallbackPID()); len(wins) > 0 {
		bringToFront(wins[0])
	}
}

// terminate posts WM_CLOSE to the process's top-level windows, the closest
// Windows has to SIGTERM for a GUI program. It reports false when the
// process has no window to ask, so the caller kills right away.
func terminate(p *os.Process) bool {
	wins := topWindows(p.Pid)
	for _, hwnd := range wins {
		procPostMessageW.Call(uintptr(hwnd), wmClose, 0, 0)
	}
	return len(wins) > 0
}
