package native

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

const (
	losslessProfileTitle = "Yui"
	losslessSettingsDir  = "Lossless Scaling"
	losslessSettingsFile = "Settings.xml"
)

// LosslessScalingProfile configures the temporary Lossless Scaling profile Yui
// writes into %LOCALAPPDATA%\Lossless Scaling\Settings.xml before launch and
// removes when the session ends. Zero values take kiosk-safe defaults.
type LosslessScalingProfile struct {
	FrameGeneration string `json:"frame_generation,omitempty"` // "LSFG3" (default), "LSFG2", "Off"
	Multiplier      int    `json:"multiplier,omitempty"`       // 2..4 (default 2)
	PerformanceMode *bool  `json:"performance_mode,omitempty"` // default true
	FlowScale       int    `json:"flow_scale,omitempty"`       // 25..100 (default 75)
	ScalingType     string `json:"scaling_type,omitempty"`     // "Off" (default), "LS1", "FSR", "NIS", "SharpBilinear", "Integer", "Nearest"
	CaptureAPI      string `json:"capture_api,omitempty"`      // "WGC" (default), "DXGI"
	AutoScaleDelay  *int   `json:"auto_scale_delay,omitempty"` // 0..30 seconds (default 3)
	DrawFPS         bool   `json:"draw_fps,omitempty"`
}

func (p LosslessScalingProfile) normalized() normalizedLosslessProfile {
	fg := "LSFG3"
	switch p.FrameGeneration {
	case "LSFG3", "LSFG2", "Off":
		fg = p.FrameGeneration
	}
	mult := p.Multiplier
	if mult < 2 || mult > 4 {
		mult = 2
	}
	perf := true
	if p.PerformanceMode != nil {
		perf = *p.PerformanceMode
	}
	flow := p.FlowScale
	if flow == 0 {
		flow = 75
	}
	if flow < 25 {
		flow = 25
	} else if flow > 100 {
		flow = 100
	}
	scaling := "Off"
	switch p.ScalingType {
	case "Off", "LS1", "FSR", "NIS", "SGSR", "BicubicCAS", "Anime4K", "XBR", "SharpBilinear", "Integer", "Nearest":
		scaling = p.ScalingType
	}
	capture := "WGC"
	switch p.CaptureAPI {
	case "WGC", "DXGI":
		capture = p.CaptureAPI
	}
	delay := 3
	if p.AutoScaleDelay != nil {
		delay = *p.AutoScaleDelay
		if delay < 0 {
			delay = 0
		} else if delay > 30 {
			delay = 30
		}
	}
	return normalizedLosslessProfile{
		frameGeneration: fg,
		multiplier:      mult,
		performanceMode: perf,
		flowScale:       flow,
		scalingType:     scaling,
		captureAPI:      capture,
		autoScaleDelay:  delay,
		drawFPS:         p.DrawFPS,
	}
}

type normalizedLosslessProfile struct {
	frameGeneration string
	multiplier      int
	performanceMode bool
	flowScale       int
	scalingType     string
	captureAPI      string
	autoScaleDelay  int
	drawFPS         bool
}

func normalizeLosslessProfile(p *LosslessScalingProfile) error {
	if p == nil {
		return nil
	}
	switch p.FrameGeneration {
	case "", "LSFG3", "LSFG2", "Off":
	default:
		return userErrorf("invalid lossless_scaling_profile.frame_generation")
	}
	if p.Multiplier != 0 && (p.Multiplier < 2 || p.Multiplier > 4) {
		return userErrorf("lossless_scaling_profile.multiplier must be 2-4")
	}
	if p.FlowScale != 0 && (p.FlowScale < 25 || p.FlowScale > 100) {
		return userErrorf("lossless_scaling_profile.flow_scale must be 25-100")
	}
	switch p.ScalingType {
	case "", "Off", "LS1", "FSR", "NIS", "SGSR", "BicubicCAS", "Anime4K", "XBR", "SharpBilinear", "Integer", "Nearest":
	default:
		return userErrorf("invalid lossless_scaling_profile.scaling_type")
	}
	switch p.CaptureAPI {
	case "", "WGC", "DXGI":
	default:
		return userErrorf("invalid lossless_scaling_profile.capture_api")
	}
	if p.AutoScaleDelay != nil && (*p.AutoScaleDelay < 0 || *p.AutoScaleDelay > 30) {
		return userErrorf("lossless_scaling_profile.auto_scale_delay must be 0-30")
	}
	return nil
}

// losslessSettingsPath returns %LOCALAPPDATA%\Lossless Scaling\Settings.xml.
func losslessSettingsPath() (string, error) {
	base := os.Getenv("LOCALAPPDATA")
	if base == "" {
		return "", errors.New("LOCALAPPDATA is not set")
	}
	return filepath.Join(base, losslessSettingsDir, losslessSettingsFile), nil
}

const defaultLosslessSettingsXML = `<?xml version="1.0" encoding="utf-8"?>
<Settings xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <MinimizeToTray>true</MinimizeToTray>
  <GameProfiles>
    <Profile>
      <Title>Default</Title>
      <AutoScale>false</AutoScale>
      <AutoScaleDelay>0</AutoScaleDelay>
      <ScalingMode>Auto</ScalingMode>
      <ScalingFitMode>AspectRatio</ScalingFitMode>
      <ScalingType>Off</ScalingType>
      <FrameGeneration>Off</FrameGeneration>
      <LSFG3Mode1>FIXED</LSFG3Mode1>
      <LSFG3Multiplier>2</LSFG3Multiplier>
      <LSFGFlowScale>75</LSFGFlowScale>
      <LSFGSize>PERFORMANCE</LSFGSize>
      <CaptureApi>WGC</CaptureApi>
      <DrawFps>false</DrawFps>
      <ClipCursor>false</ClipCursor>
      <SyncMode>DEFAULT</SyncMode>
      <MaxFrameLatency>1</MaxFrameLatency>
    </Profile>
  </GameProfiles>
</Settings>
`

func xmlEscapeText(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

var profileBlockPattern = regexp.MustCompile(`(?s)<Profile>.*?</Profile>`)

func xmlTagValue(block, tag string) (string, bool) {
	open := "<" + tag + ">"
	close := "</" + tag + ">"
	a := strings.Index(block, open)
	if a < 0 {
		return "", false
	}
	rest := block[a+len(open):]
	b := strings.Index(rest, close)
	if b < 0 {
		return "", false
	}
	return rest[:b], true
}

func setXMLTag(block, tag, value, nl, indent string) string {
	open := "<" + tag + ">"
	close := "</" + tag + ">"
	escaped := xmlEscapeText(value)
	if a := strings.Index(block, open); a >= 0 {
		if b := strings.Index(block[a+len(open):], close); b >= 0 {
			end := a + len(open) + b
			return block[:a+len(open)] + escaped + block[end:]
		}
	}
	endTag := "</Profile>"
	if idx := strings.LastIndex(block, endTag); idx >= 0 {
		insert := indent + open + escaped + close + nl
		lineStart := strings.LastIndex(block[:idx], "\n")
		if lineStart < 0 {
			lineStart = 0
		} else {
			lineStart++
		}
		return block[:lineStart] + insert + block[lineStart:]
	}
	return block
}

func setTopLevelXMLTag(xmlText, tag, value, nl string) string {
	open := "<" + tag + ">"
	close := "</" + tag + ">"
	escaped := xmlEscapeText(value)
	// Only replace outside <GameProfiles> so we never touch a profile tag.
	gpIdx := strings.Index(xmlText, "<GameProfiles>")
	searchArea := xmlText
	if gpIdx >= 0 {
		searchArea = xmlText[:gpIdx]
	}
	if a := strings.Index(searchArea, open); a >= 0 {
		if b := strings.Index(searchArea[a+len(open):], close); b >= 0 {
			end := a + len(open) + b
			return xmlText[:a+len(open)] + escaped + xmlText[end:]
		}
	}
	if gpIdx >= 0 {
		lineStart := strings.LastIndex(xmlText[:gpIdx], "\n")
		if lineStart < 0 {
			lineStart = 0
		} else {
			lineStart++
		}
		return xmlText[:lineStart] + "  " + open + escaped + close + nl + xmlText[lineStart:]
	}
	return xmlText
}

// applyLosslessProfile returns Settings.xml with a managed "Yui" profile targeting
// targetExe (basename, e.g. "Dolphin.exe" or "Cemu.exe"). Existing user profiles
// are preserved; any prior "Yui" profile is replaced.
func applyLosslessProfile(xmlText, targetExe string, profile LosslessScalingProfile) (string, error) {
	targetExe = filepath.Base(strings.TrimSpace(targetExe))
	if targetExe == "" || targetExe == "." || targetExe == string(filepath.Separator) {
		return "", errors.New("lossless scaling target executable is empty")
	}
	cleaned := strings.TrimPrefix(xmlText, "\uFEFF")
	if strings.TrimSpace(cleaned) == "" {
		cleaned = defaultLosslessSettingsXML
	}
	nl := "\n"
	if strings.Contains(cleaned, "\r\n") {
		nl = "\r\n"
	}
	gpClose := strings.Index(cleaned, "</GameProfiles>")
	if gpClose < 0 {
		return "", errors.New("Lossless Scaling Settings.xml has no GameProfiles section")
	}

	// Pick Default (or the first profile) as a template so newer LS tags stay intact.
	matches := profileBlockPattern.FindAllStringIndex(cleaned, -1)
	var template string
	for _, m := range matches {
		block := cleaned[m[0]:m[1]]
		if title, ok := xmlTagValue(block, "Title"); ok && strings.TrimSpace(title) == "Default" {
			template = block
			break
		}
	}
	if template == "" && len(matches) > 0 {
		template = cleaned[matches[0][0]:matches[0][1]]
	}
	if template == "" {
		template = "<Profile>" + nl + "      <Title>Default</Title>" + nl + "    </Profile>"
	}

	// Remove any existing managed Yui profile first.
	withoutYui, _ := removeLosslessProfile(cleaned)
	withoutYui = setTopLevelXMLTag(withoutYui, "MinimizeToTray", "true", nl)

	n := profile.normalized()
	size := "BALANCED"
	if n.performanceMode {
		size = "PERFORMANCE"
	}
	ours := template
	for _, kv := range [][2]string{
		{"Title", losslessProfileTitle},
		{"Path", targetExe},
		{"Filter", targetExe},
		{"AutoScale", "true"},
		{"AutoScaleDelay", strconv.Itoa(n.autoScaleDelay)},
		{"ScalingMode", "Auto"},
		{"ScalingFitMode", "AspectRatio"},
		{"ScalingType", n.scalingType},
		{"FrameGeneration", n.frameGeneration},
		{"LSFG3Mode1", "FIXED"},
		{"LSFG3Multiplier", strconv.Itoa(n.multiplier)},
		{"LSFGFlowScale", strconv.Itoa(n.flowScale)},
		{"LSFGSize", size},
		{"CaptureApi", n.captureAPI},
		{"DrawFps", strconv.FormatBool(n.drawFPS)},
		{"ClipCursor", "false"},
		{"SyncMode", "DEFAULT"},
		{"MaxFrameLatency", "1"},
	} {
		ours = setXMLTag(ours, kv[0], kv[1], nl, "      ")
	}

	at := strings.Index(withoutYui, "</GameProfiles>")
	if at < 0 {
		return "", errors.New("Lossless Scaling Settings.xml lost GameProfiles section")
	}
	lineStart := strings.LastIndex(withoutYui[:at], "\n")
	if lineStart < 0 {
		lineStart = at
	} else {
		lineStart++
	}
	return withoutYui[:lineStart] + "    " + ours + nl + withoutYui[lineStart:], nil
}

// removeLosslessProfile removes the managed "Yui" profile block from Settings.xml.
func removeLosslessProfile(xmlText string) (string, bool) {
	cleaned := strings.TrimPrefix(xmlText, "\uFEFF")
	matches := profileBlockPattern.FindAllStringIndex(cleaned, -1)
	if len(matches) == 0 {
		return cleaned, false
	}
	var out strings.Builder
	last := 0
	removed := false
	for _, m := range matches {
		block := cleaned[m[0]:m[1]]
		title, ok := xmlTagValue(block, "Title")
		if !ok || strings.TrimSpace(title) != losslessProfileTitle {
			continue
		}
		removed = true
		start := strings.LastIndex(cleaned[:m[0]], "\n")
		if start < 0 {
			start = 0
		} else {
			start++
		}
		end := m[1]
		if end < len(cleaned) && cleaned[end] == '\r' {
			end++
		}
		if end < len(cleaned) && cleaned[end] == '\n' {
			end++
		}
		if start > last {
			out.WriteString(cleaned[last:start])
		}
		last = end
	}
	if !removed {
		return cleaned, false
	}
	out.WriteString(cleaned[last:])
	return out.String(), true
}

// writeYuiLosslessProfile atomically installs the managed "Yui" profile into settingsPath.
// On first edit of an existing file, it keeps a one-time Settings.xml.yui-backup.
func writeYuiLosslessProfile(settingsPath, targetExe string, profile LosslessScalingProfile) error {
	var existing string
	data, err := os.ReadFile(settingsPath)
	if err == nil {
		existing = string(data)
		backup := settingsPath + ".yui-backup"
		if _, statErr := os.Stat(backup); os.IsNotExist(statErr) {
			_ = writeFileAtomic(backup, data)
		}
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("read Lossless Scaling settings: %w", err)
	}
	updated, err := applyLosslessProfile(existing, targetExe, profile)
	if err != nil {
		return err
	}
	return writeFileAtomic(settingsPath, []byte(updated))
}

// clearYuiLosslessProfile removes the managed "Yui" profile from settingsPath.
func clearYuiLosslessProfile(settingsPath string) error {
	data, err := os.ReadFile(settingsPath)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	updated, removed := removeLosslessProfile(string(data))
	if !removed {
		return nil
	}
	return writeFileAtomic(settingsPath, []byte(updated))
}
