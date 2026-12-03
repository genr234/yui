package session

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestSavedSessionsPassRailsJSONThroughAndKeepItsErrorCodes(t *testing.T) {
	var got []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = append(got, r.Method+" "+r.URL.RequestURI()+" "+r.Header.Get("Authorization"))
		switch r.URL.Path {
		case "/api/kiosk/saved_sessions":
			w.Write([]byte(`[{"id":"7","title":"Mario Kart Wii","tickets":[{"name":"Ann"}]}]`))
		case "/api/kiosk/saved_sessions/ticket/AAAAAAAAAAAAAAAA":
			w.WriteHeader(http.StatusForbidden)
			w.Write([]byte(`{"error":"other_account"}`))
		case "/api/kiosk/saved_sessions/7":
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	saved := NewSavedSessions(srv.URL, "device-token")
	ctx := context.Background()

	list, err := saved.List(ctx, "dev.genr.wii-arcade", 5)
	if err != nil {
		t.Fatal(err)
	}
	var sessions []struct {
		Title   string `json:"title"`
		Tickets []struct {
			Name string `json:"name"`
		} `json:"tickets"`
	}
	if err := json.Unmarshal(list, &sessions); err != nil || len(sessions) != 1 || sessions[0].Tickets[0].Name != "Ann" {
		t.Fatalf("list = %s (%v)", list, err)
	}

	_, err = saved.Ticket(ctx, "AAAAAAAAAAAAAAAA")
	var savedErr *SavedError
	if !errors.As(err, &savedErr) || savedErr.Code != "other_account" || savedErr.Status != http.StatusForbidden {
		t.Fatalf("ticket error = %#v", err)
	}

	if err := saved.Delete(ctx, "7"); err != nil {
		t.Fatalf("delete: %v", err)
	}

	want := []string{
		"GET /api/kiosk/saved_sessions?app_id=dev.genr.wii-arcade&limit=5 Bearer device-token",
		"GET /api/kiosk/saved_sessions/ticket/AAAAAAAAAAAAAAAA Bearer device-token",
		"DELETE /api/kiosk/saved_sessions/7 Bearer device-token",
	}
	if len(got) != len(want) {
		t.Fatalf("requests = %q", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("request %d = %q, want %q", i, got[i], want[i])
		}
	}
}
