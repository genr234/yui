//go:build windows

package native

import (
	"log"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const swShowMinNoActive = 7

var (
	allWinSearchMu  sync.Mutex
	allWinSearchPID uint32
	allWinSearchOut []windows.HWND
	allWinCallback  = windows.NewCallback(func(hwnd windows.HWND, _ uintptr) uintptr {
		var pid uint32
		if _, err := windows.GetWindowThreadProcessId(hwnd, &pid); err != nil || pid != allWinSearchPID {
			return 1
		}
		if owner, _, _ := procGetWindow.Call(uintptr(hwnd), gwOwner); owner != 0 {
			return 1
		}
		allWinSearchOut = append(allWinSearchOut, hwnd)
		return 1
	})
)

// allTopWindows returns all unowned top-level windows of pid, including hidden
// tray windows, so WM_CLOSE reaches programs running minimized to the tray.
func allTopWindows(pid int) []windows.HWND {
	if pid <= 0 {
		return nil
	}
	allWinSearchMu.Lock()
	defer allWinSearchMu.Unlock()
	allWinSearchPID = uint32(pid)
	allWinSearchOut = nil
	_ = windows.EnumWindows(allWinCallback, nil)
	out := allWinSearchOut
	allWinSearchOut = nil
	return out
}

func postCloseAll(pid int) bool {
	wins := allTopWindows(pid)
	for _, hwnd := range wins {
		procPostMessageW.Call(uintptr(hwnd), wmClose, 0, 0)
	}
	return len(wins) > 0
}

func isLosslessExeName(name string) bool {
	return strings.EqualFold(name, "LosslessScaling.exe") || strings.EqualFold(name, "Lossless Scaling.exe")
}

// closeExistingLosslessScaling gracefully closes any running Lossless Scaling
// instance so single-instance checks do not cause our launch to exit early and
// so its in-memory Settings.xml is flushed before Yui updates it.
func closeExistingLosslessScaling(grace time.Duration) {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return
	}
	defer windows.CloseHandle(snap)

	self := uint32(os.Getpid())
	var pids []uint32
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(snap, &entry); err == nil; err = windows.Process32Next(snap, &entry) {
		if entry.ProcessID == self || entry.ProcessID == 0 {
			continue
		}
		exe := windows.UTF16ToString(entry.ExeFile[:])
		if isLosslessExeName(exe) {
			pids = append(pids, entry.ProcessID)
		}
	}
	if len(pids) == 0 {
		return
	}
	handles := make([]windows.Handle, 0, len(pids))
	for _, pid := range pids {
		postCloseAll(int(pid))
		if h, err := windows.OpenProcess(windows.SYNCHRONIZE|windows.PROCESS_TERMINATE, false, pid); err == nil {
			handles = append(handles, h)
		}
	}
	deadline := time.Now().Add(grace)
	for _, h := range handles {
		rem := time.Until(deadline)
		if rem < 0 {
			rem = 0
		}
		waitMs := uint32(rem / time.Millisecond)
		if st, _ := windows.WaitForSingleObject(h, waitMs); st != windows.WAIT_OBJECT_0 {
			if err := windows.TerminateProcess(h, 1); err != nil {
				log.Printf("native: could not terminate existing Lossless Scaling: %v", err)
			}
		}
		windows.CloseHandle(h)
	}
}

// stopScalerProcess closes Lossless Scaling gracefully via WM_CLOSE before
// falling back to Kill so Settings.xml is not corrupted and the scaling
// overlay and tray icon tear down cleanly.
func stopScalerProcess(cmd *exec.Cmd, done <-chan struct{}, grace time.Duration) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	if postCloseAll(cmd.Process.Pid) {
		select {
		case <-done:
			return
		case <-time.After(grace):
		}
	}
	_ = cmd.Process.Kill()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
	}
}

// minimizeScalerQuietly minimizes any visible Lossless Scaling window without
// activating it, in case MinimizeToTray was not yet applied.
func minimizeScalerQuietly(pid int, stop <-chan struct{}) {
	deadline := time.Now().Add(3 * time.Second)
	ticker := time.NewTicker(150 * time.Millisecond)
	defer ticker.Stop()
	for time.Now().Before(deadline) {
		if wins := topWindows(pid); len(wins) > 0 {
			for _, hwnd := range wins {
				procShowWindow.Call(uintptr(hwnd), swShowMinNoActive)
			}
			return
		}
		select {
		case <-stop:
			return
		case <-ticker.C:
		}
	}
}
