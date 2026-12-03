//go:build !windows

package metrics

import (
	"os"
	"runtime"
	"strconv"
	"strings"
)

type platformState struct {
	hasSysCPU bool
	prevIdle  uint64
	prevTotal uint64
}

func (s *Sampler) samplePlatform(_ int) Sample {
	var out Sample
	if runtime.GOOS == "linux" {
		if cpu, ok := s.sampleLinuxCPU(); ok {
			out.CPUPercent = ptrFloat(cpu)
		}
		out.RAMUsedMB, out.RAMTotalMB = sampleLinuxRAM()
		return out
	}
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)
	out.RAMUsedMB = ms.Sys / (1024 * 1024)
	return out
}

func (s *Sampler) sampleLinuxCPU() (float64, bool) {
	data, err := os.ReadFile("/proc/stat")
	if err != nil {
		return 0, false
	}
	first, _, _ := strings.Cut(string(data), "\n")
	fields := strings.Fields(first)
	if len(fields) < 5 || fields[0] != "cpu" {
		return 0, false
	}
	var total, idle uint64
	for i, f := range fields[1:] {
		v, err := strconv.ParseUint(f, 10, 64)
		if err != nil {
			continue
		}
		total += v
		if i == 3 || i == 4 { // idle + iowait
			idle += v
		}
	}
	var pct float64
	var ok bool
	if s.osState.hasSysCPU && total > s.osState.prevTotal {
		dTotal := total - s.osState.prevTotal
		dIdle := idle - s.osState.prevIdle
		if dTotal >= dIdle {
			pct = float64(dTotal-dIdle) * 100 / float64(dTotal)
			ok = true
		}
	}
	s.osState.hasSysCPU = true
	s.osState.prevIdle = idle
	s.osState.prevTotal = total
	return pct, ok
}

func sampleLinuxRAM() (usedMB, totalMB uint64) {
	data, err := os.ReadFile("/proc/meminfo")
	if err != nil {
		return 0, 0
	}
	var totalKB, availKB uint64
	for _, line := range strings.Split(string(data), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		v, err := strconv.ParseUint(fields[1], 10, 64)
		if err != nil {
			continue
		}
		switch fields[0] {
		case "MemTotal:":
			totalKB = v
		case "MemAvailable:":
			availKB = v
		}
	}
	if totalKB > 0 {
		totalMB = totalKB / 1024
		if totalKB >= availKB {
			usedMB = (totalKB - availKB) / 1024
		}
	}
	return usedMB, totalMB
}

func (s *Sampler) closePlatform() {}
