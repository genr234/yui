//go:build !windows

package native

import (
	"os/exec"
	"syscall"
	"time"
)

func closeExistingLosslessScaling(time.Duration) {}

func stopScalerProcess(cmd *exec.Cmd, done <-chan struct{}, grace time.Duration) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	if cmd.Process.Signal(syscall.SIGTERM) == nil {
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

func minimizeScalerQuietly(int, <-chan struct{}) {}
