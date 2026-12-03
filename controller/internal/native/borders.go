package native

// Floating Yui border windows: Lossless Scaling 3.x renders a fullscreen
// WS_EX_TOPMOST flip-model window over the entire display, covering the main
// kiosk Chrome window's letterbox bars. BorderHost places two borderless
// WS_EX_TOPMOST | WS_EX_NOACTIVATE strip windows strictly above and below the
// placed game rectangle (over Lossless Scaling's black letterbox bands) so Yui's
// borders stay visible, animated, and clickable without stealing focus or
// interrupting WGC capture.

const minBorderHeight = 80 // matches platform/src/sdk/game-rect.ts MIN_BAR_PX

// BorderRects holds the physical-pixel rectangles of the top and bottom
// letterbox bars around a placed game window. Either side is nil when too
// short (< minBorderHeight) to show a bar.
type BorderRects struct {
	Top    *Rect
	Bottom *Rect
}

// Any reports whether at least one border strip should be shown.
func (b BorderRects) Any() bool {
	return b.Top != nil || b.Bottom != nil
}

// Equal reports whether two BorderRects describe identical strips.
func (b BorderRects) Equal(other BorderRects) bool {
	return rectPtrEqual(b.Top, other.Top) && rectPtrEqual(b.Bottom, other.Bottom)
}

func rectPtrEqual(a, b *Rect) bool {
	if a == nil || b == nil {
		return a == b
	}
	return *a == *b
}

// ComputeBorderRects returns the top and bottom bar rectangles in physical
// screen pixels around game on screen.
func ComputeBorderRects(game Rect, screen Screen) BorderRects {
	if screen.W <= 0 || screen.H <= 0 || game.W <= 0 || game.H <= 0 {
		return BorderRects{}
	}
	var out BorderRects
	if topH := game.Y; topH >= minBorderHeight {
		r := Rect{X: 0, Y: 0, W: screen.W, H: topH}
		out.Top = &r
	}
	bottomY := game.Y + game.H
	if bottomH := screen.H - bottomY; bottomH >= minBorderHeight {
		r := Rect{X: 0, Y: bottomY, W: screen.W, H: bottomH}
		out.Bottom = &r
	}
	return out
}

// BorderHost creates floating border sessions for native games running under a
// fullscreen scaler.
type BorderHost interface {
	Start(scalerPID int) BorderSession
}

// BorderSession controls the floating top and bottom border windows for one
// running native session. Implementations must be safe for concurrent use.
type BorderSession interface {
	Update(game Rect, screen Screen)
	SetVisible(visible bool)
	Close()
}

type noBorderHost struct{}

func (noBorderHost) Start(int) BorderSession { return noBorderSession{} }

type noBorderSession struct{}

func (noBorderSession) Update(Rect, Screen) {}
func (noBorderSession) SetVisible(bool)     {}
func (noBorderSession) Close()              {}

// SystemBorderHost is the platform BorderHost: launches two lightweight
// borderless Chrome --app windows styled WS_EX_TOPMOST | WS_EX_NOACTIVATE |
// WS_EX_TOOLWINDOW on Windows, and is a no-op elsewhere.
type SystemBorderHost struct {
	// ChromePath resolves chrome.exe on the kiosk.
	ChromePath func() string
	// BarURL returns the authenticated controller URL for pos ("top" or "bottom").
	BarURL func(pos string) string
	// ProfileDir holds lightweight Chrome user-data directories (top/, bottom/).
	ProfileDir string
}
