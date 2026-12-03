package platform

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"kiosk/controller/internal/config"
)

func TestHandleBarsAuthAndRendering(t *testing.T) {
	rt := &Runtime{
		cfg: config.Config{
			PlatformHTTPAddr:    "127.0.0.1:4193",
			PlatformBridgeAddr:  "127.0.0.1:4194",
			PlatformBridgeToken: "secret-tok",
		},
	}

	// Missing token rejected.
	rec := httptest.NewRecorder()
	rt.handleBars(rec, httptest.NewRequest(http.MethodGet, "/bars?pos=top", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("missing token status = %d, want 401", rec.Code)
	}

	// Invalid pos rejected.
	rec = httptest.NewRecorder()
	rt.handleBars(rec, httptest.NewRequest(http.MethodGet, "/bars?pos=left&token=secret-tok", nil))
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("bad pos status = %d, want 400", rec.Code)
	}

	// Valid top bar.
	rec = httptest.NewRecorder()
	rt.handleBars(rec, httptest.NewRequest(http.MethodGet, "/bars?pos=top&token=secret-tok", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("top bar status = %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	for _, want := range []string{
		"<title>Yui Bar Top</title>",
		`window.__YUI_BAR_MODE="top"`,
		`ws://127.0.0.1:4194/ws?token=secret-tok`,
		`<script src="/platform.js"></script>`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("top bar HTML missing %q:\n%s", want, body)
		}
	}

	// Valid bottom bar.
	rec = httptest.NewRecorder()
	rt.handleBars(rec, httptest.NewRequest(http.MethodGet, "/bars?pos=bottom&token=secret-tok", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "<title>Yui Bar Bottom</title>") {
		t.Fatalf("bottom bar unexpected: code=%d body=%s", rec.Code, rec.Body.String())
	}
}
