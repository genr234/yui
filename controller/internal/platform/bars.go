package platform

import (
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
)

// handleBars serves a lightweight standalone page for one Yui letterbox bar
// ("top" or "bottom"), hosted inside a floating WS_EX_TOPMOST | WS_EX_NOACTIVATE
// border window above Lossless Scaling's black letterbox bands on Windows.
func (r *Runtime) handleBars(w http.ResponseWriter, req *http.Request) {
	if req.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if r.cfg.PlatformBridgeToken != "" {
		token := req.URL.Query().Get("token")
		if subtle.ConstantTimeCompare([]byte(token), []byte(r.cfg.PlatformBridgeToken)) != 1 {
			http.Error(w, "bridge token required", http.StatusUnauthorized)
			return
		}
	}

	pos := req.URL.Query().Get("pos")
	var title string
	switch pos {
	case "top":
		title = "Yui Bar Top"
	case "bottom":
		title = "Yui Bar Bottom"
	default:
		http.Error(w, "pos must be top or bottom", http.StatusBadRequest)
		return
	}

	bridgeURL := "ws://" + localhost(r.cfg.PlatformBridgeAddr) + "/ws"
	if r.cfg.PlatformBridgeToken != "" {
		bridgeURL += "?token=" + r.cfg.PlatformBridgeToken
	}
	httpURL := "http://" + localhost(r.cfg.PlatformHTTPAddr)
	devServer := strings.TrimRight(r.cfg.PlatformDevServer, "/")

	mustJSON := func(v string) string {
		b, _ := json.Marshal(v)
		return string(b)
	}

	var scriptTag string
	if devServer != "" {
		scriptTag = fmt.Sprintf(`<script type="module" src=%s></script>`, mustJSON(devServer+"/src/main.ts"))
	} else {
		scriptTag = `<script src="/platform.js"></script>`
	}

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Frame-Options", "DENY")
	_, _ = fmt.Fprintf(w, `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>%s</title>
<style>html,body{margin:0;padding:0;width:100%%;height:100%%;overflow:hidden;background:#2a84cb;user-select:none;}</style>
<script>
window.__YUI_BRIDGE_URL=%s;
window.__YUI_PLATFORM_HTTP=%s;
window.__YUI_PLATFORM_HTTP_TOKEN=%s;
window.__YUI_PLATFORM_DEV_SERVER=%s;
window.__YUI_BAR_MODE=%s;
</script>
</head>
<body>%s</body>
</html>
`,
		title,
		mustJSON(bridgeURL),
		mustJSON(httpURL),
		mustJSON(r.cfg.PlatformBridgeToken),
		mustJSON(devServer),
		mustJSON(pos),
		scriptTag,
	)
}
