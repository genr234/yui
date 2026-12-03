package metrics

import (
	"math"
	"sync"
	"time"
)

// Sample is a single live snapshot of kiosk performance metrics for the
// optional in-game stats HUD.
type Sample struct {
	CPUPercent     *float64 `json:"cpu_percent,omitempty"`
	ProcCPUPercent *float64 `json:"proc_cpu_percent,omitempty"`
	GPUPercent     *float64 `json:"gpu_percent,omitempty"`
	RAMUsedMB      uint64   `json:"ram_used_mb"`
	RAMTotalMB     uint64   `json:"ram_total_mb"`
	ProcRAMMB      uint64   `json:"proc_ram_mb,omitempty"`
	PID            int      `json:"pid,omitempty"`
	AppID          string   `json:"app_id,omitempty"`
	SampledAt      string   `json:"sampled_at"`
}

// Sampler tracks previous CPU ticks across calls so each Sample returns
// instantaneous utilization percentages without spawning external tools.
type Sampler struct {
	mu      sync.Mutex
	osState platformState
}

// NewSampler creates a fresh metrics Sampler.
func NewSampler() *Sampler {
	return &Sampler{}
}

// Sample reads current CPU, GPU, and memory usage, plus process-specific CPU
// and memory when pid > 0.
func (s *Sampler) Sample(pid int, appID string) Sample {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := s.samplePlatform(pid)
	out.PID = pid
	out.AppID = appID
	out.SampledAt = time.Now().UTC().Format(time.RFC3339)
	return out
}

// Close releases any platform query handles held by the sampler.
func (s *Sampler) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closePlatform()
}

func round1(v float64) float64 {
	if math.IsNaN(v) || math.IsInf(v, 0) {
		return 0
	}
	if v < 0 {
		v = 0
	} else if v > 100 {
		v = 100
	}
	return math.Round(v*10) / 10
}

func ptrFloat(v float64) *float64 {
	r := round1(v)
	return &r
}
