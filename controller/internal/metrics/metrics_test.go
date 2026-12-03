package metrics

import "testing"

func TestSamplerReturnsTimestampedSample(t *testing.T) {
	s := NewSampler()
	defer s.Close()

	sample := s.Sample(1234, "dev.genr.wii-arcade")
	if sample.SampledAt == "" {
		t.Fatal("expected SampledAt to be set")
	}
	if sample.PID != 1234 || sample.AppID != "dev.genr.wii-arcade" {
		t.Fatalf("pid/app = %d/%q", sample.PID, sample.AppID)
	}
}

func TestRound1ClampsBounds(t *testing.T) {
	if got := round1(-5.4); got != 0 {
		t.Fatalf("got %v, want 0", got)
	}
	if got := round1(142.8); got != 100 {
		t.Fatalf("got %v, want 100", got)
	}
	if got := round1(37.46); got != 37.5 {
		t.Fatalf("got %v, want 37.5", got)
	}
}
