package native

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestApplyAndRemoveLosslessProfile(t *testing.T) {
	existing := "<?xml version=\"1.0\" encoding=\"utf-8\"?>\r\n<Settings>\r\n  <Hotkey>S</Hotkey>\r\n  <GameProfiles>\r\n    <Profile>\r\n      <Title>Default</Title>\r\n      <AutoScale>false</AutoScale>\r\n      <AutoScaleDelay>0</AutoScaleDelay>\r\n      <ScalingMode>Auto</ScalingMode>\r\n      <ScalingFitMode>Fullscreen</ScalingFitMode>\r\n      <ScalingType>LS1</ScalingType>\r\n      <FrameGeneration>Off</FrameGeneration>\r\n      <LSFG3Mode1>FIXED</LSFG3Mode1>\r\n      <LSFG3Multiplier>2</LSFG3Multiplier>\r\n      <LSFGFlowScale>100</LSFGFlowScale>\r\n      <LSFGSize>BALANCED</LSFGSize>\r\n      <CaptureApi>DXGI</CaptureApi>\r\n      <DrawFps>false</DrawFps>\r\n      <ClipCursor>true</ClipCursor>\r\n    </Profile>\r\n    <Profile>\r\n      <Title>User Game</Title>\r\n      <Path>other.exe</Path>\r\n      <AutoScale>true</AutoScale>\r\n    </Profile>\r\n  </GameProfiles>\r\n</Settings>\r\n"

	delay := 4
	perf := true
	updated, err := applyLosslessProfile(existing, "Dolphin-x64/Dolphin.exe", LosslessScalingProfile{
		FrameGeneration: "LSFG3",
		Multiplier:      3,
		PerformanceMode: &perf,
		FlowScale:       75,
		ScalingType:     "Off",
		CaptureAPI:      "WGC",
		AutoScaleDelay:  &delay,
		DrawFPS:         true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(updated, "<MinimizeToTray>true</MinimizeToTray>") {
		t.Fatalf("MinimizeToTray not enabled:\n%s", updated)
	}
	if !strings.Contains(updated, "<Title>Default</Title>\r\n      <AutoScale>false</AutoScale>") {
		t.Fatalf("Default profile modified:\n%s", updated)
	}
	if !strings.Contains(updated, "<Title>User Game</Title>") {
		t.Fatalf("User profile lost:\n%s", updated)
	}
	yuiStart := strings.Index(updated, "<Title>Yui</Title>")
	if yuiStart < 0 {
		t.Fatalf("Yui profile missing:\n%s", updated)
	}
	yuiBlock := updated[yuiStart:]
	yuiBlock = yuiBlock[:strings.Index(yuiBlock, "</Profile>")]
	for _, want := range []string{
		"<Path>Dolphin.exe</Path>",
		"<Filter>Dolphin.exe</Filter>",
		"<AutoScale>true</AutoScale>",
		"<AutoScaleDelay>4</AutoScaleDelay>",
		"<ScalingMode>Auto</ScalingMode>",
		"<ScalingFitMode>AspectRatio</ScalingFitMode>",
		"<ScalingType>Off</ScalingType>",
		"<FrameGeneration>LSFG3</FrameGeneration>",
		"<LSFG3Multiplier>3</LSFG3Multiplier>",
		"<LSFGFlowScale>75</LSFGFlowScale>",
		"<LSFGSize>PERFORMANCE</LSFGSize>",
		"<CaptureApi>WGC</CaptureApi>",
		"<DrawFps>true</DrawFps>",
		"<ClipCursor>false</ClipCursor>",
	} {
		if !strings.Contains(yuiBlock, want) {
			t.Errorf("Yui profile missing %s:\n%s", want, yuiBlock)
		}
	}

	// Reapplying replaces the previous Yui profile rather than duplicating it.
	again, err := applyLosslessProfile(updated, "Cemu.exe", LosslessScalingProfile{})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(again, "<Title>Yui</Title>") != 1 {
		t.Fatalf("expected 1 Yui profile, got:\n%s", again)
	}
	if !strings.Contains(again, "<Path>Cemu.exe</Path>") {
		t.Fatalf("expected Cemu.exe in replaced profile:\n%s", again)
	}

	// Removing leaves Default and User Game intact.
	cleaned, removed := removeLosslessProfile(again)
	if !removed {
		t.Fatal("expected Yui profile to be removed")
	}
	if strings.Contains(cleaned, "<Title>Yui</Title>") {
		t.Fatalf("Yui profile still present:\n%s", cleaned)
	}
	if !strings.Contains(cleaned, "<Title>User Game</Title>") {
		t.Fatalf("User profile lost after remove:\n%s", cleaned)
	}
}

func TestWriteAndClearYuiLosslessProfileCreatesBackupAndSeedsFreshFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "Lossless Scaling", "Settings.xml")

	// Fresh install with no Settings.xml yet: seeds a valid Settings.xml.
	if err := writeYuiLosslessProfile(path, "Dolphin.exe", LosslessScalingProfile{}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), "<Title>Yui</Title>") || !strings.Contains(string(data), "<Path>Dolphin.exe</Path>") {
		t.Fatalf("seeded Settings.xml missing Yui profile:\n%s", data)
	}

	// Clear removes only Yui, keeping the seeded Default profile.
	if err := clearYuiLosslessProfile(path); err != nil {
		t.Fatal(err)
	}
	data, err = os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "<Title>Yui</Title>") || !strings.Contains(string(data), "<Title>Default</Title>") {
		t.Fatalf("after clear:\n%s", data)
	}

	// Editing an existing file creates a one-time backup.
	if err := writeYuiLosslessProfile(path, "Cemu.exe", LosslessScalingProfile{}); err != nil {
		t.Fatal(err)
	}
	backup, err := os.ReadFile(path + ".yui-backup")
	if err != nil {
		t.Fatalf("expected backup: %v", err)
	}
	if strings.Contains(string(backup), "<Title>Yui</Title>") {
		t.Fatalf("backup should contain pre-edit file without Yui profile")
	}
}

func TestLosslessScalingSetupSkipsFocusHold(t *testing.T) {
	mgr, _ := overlayRig(t)
	keeper := &keeperLog{}
	mgr.cfg.Focus = keeper
	spec := Spec{
		AppID:                "dev.example.wii",
		Runtime:              "rt1",
		Executable:           "bin/game.exe",
		LosslessScaling:      "missing-scaler",
		LosslessScalingSetup: true,
	}
	if _, err := mgr.Launch(spec); err != nil {
		t.Fatal(err)
	}
	keeper.waitFor(t, "game")
	if _, err := mgr.Stop("", false); err != nil {
		t.Fatal(err)
	}
	keeper.waitFor(t, "game,page")
}
