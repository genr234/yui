package session

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
)

// Saved sessions (session tickets): what a group was playing and who was in
// it, so they can pick it up later. Rails owns the records and their shape;
// the kiosk passes them to the overlay as they come.

// SavedError is Rails refusing a saved-session call. Code is its `error`
// value (not_found, other_account, unknown_player, ...).
type SavedError struct {
	Status int
	Code   string
}

func (e *SavedError) Error() string { return e.Code }

// SavedSessions reads and removes the kiosk account's saved sessions. It
// needs no play session.
type SavedSessions struct{ api *apiClient }

// NewSavedSessions talks to Rails as the kiosk behind deviceToken.
func NewSavedSessions(serverURL, deviceToken string) *SavedSessions {
	return &SavedSessions{api: newAPI(serverURL, deviceToken, nil)}
}

// List is the account's saved sessions, newest played first. appID and
// limit are optional.
func (s *SavedSessions) List(ctx context.Context, appID string, limit int) (json.RawMessage, error) {
	query := url.Values{}
	if appID != "" {
		query.Set("app_id", appID)
	}
	if limit > 0 {
		query.Set("limit", strconv.Itoa(limit))
	}
	path := "/api/kiosk/saved_sessions"
	if len(query) > 0 {
		path += "?" + query.Encode()
	}
	return s.api.savedCall(ctx, http.MethodGet, path, nil)
}

// Get is one saved session; its tickets say who claimed them in the
// kiosk's active play session.
func (s *SavedSessions) Get(ctx context.Context, id string) (json.RawMessage, error) {
	return s.api.savedCall(ctx, http.MethodGet, "/api/kiosk/saved_sessions/"+url.PathEscape(id), nil)
}

// Ticket finds the saved session a ticket token belongs to (a ticket the
// kiosk camera read). Another account's ticket is a SavedError other_account.
func (s *SavedSessions) Ticket(ctx context.Context, token string) (json.RawMessage, error) {
	return s.api.savedCall(ctx, http.MethodGet, "/api/kiosk/saved_sessions/ticket/"+url.PathEscape(token), nil)
}

// Delete forgets a saved session and its tickets.
func (s *SavedSessions) Delete(ctx context.Context, id string) error {
	_, err := s.api.savedCall(ctx, http.MethodDelete, "/api/kiosk/saved_sessions/"+url.PathEscape(id), nil)
	return err
}

// SaveSession saves the players of this play session that body names
// (app_id, key, title, seats [{player_id, label, data}], ...). Rails reads
// each player's name, colour and avatar itself, and sends every one of them
// their ticket.
func (m *Manager) SaveSession(ctx context.Context, body json.RawMessage) (json.RawMessage, error) {
	id, err := m.sessionID()
	if err != nil {
		return nil, err
	}
	return m.api.savedCall(ctx, http.MethodPost, "/api/kiosk/play_sessions/"+url.PathEscape(id)+"/saved_sessions", body)
}

// RestoreSession brings a saved session back in this play session: until
// EndRestore (or the session ends), a phone that opens one of its tickets
// joins as that ticket's player.
func (m *Manager) RestoreSession(ctx context.Context, savedID string) (json.RawMessage, error) {
	id, err := m.sessionID()
	if err != nil {
		return nil, err
	}
	body, _ := json.Marshal(map[string]string{"saved_session_id": savedID})
	return m.api.savedCall(ctx, http.MethodPost, "/api/kiosk/play_sessions/"+url.PathEscape(id)+"/restore", body)
}

// ClaimTicket makes a player the holder of a ticket of the saved session
// being restored (they picked their name instead of scanning their code).
func (m *Manager) ClaimTicket(ctx context.Context, playerID, ticketID string) error {
	id, err := m.sessionID()
	if err != nil {
		return err
	}
	body, _ := json.Marshal(map[string]string{"ticket_id": ticketID})
	_, err = m.api.savedCall(ctx, http.MethodPost, playerActionPath(id, playerID, "ticket"), body)
	return err
}

// EndRestore stops taking tickets in this play session.
func (m *Manager) EndRestore(ctx context.Context) error {
	id, err := m.sessionID()
	if err != nil {
		return err
	}
	_, err = m.api.savedCall(ctx, http.MethodDelete, "/api/kiosk/play_sessions/"+url.PathEscape(id)+"/restore", nil)
	return err
}

// savedCall returns a 2xx body as JSON (null when empty), or a SavedError
// with Rails's error code.
func (c *apiClient) savedCall(ctx context.Context, method, path string, body []byte) (json.RawMessage, error) {
	resp, err := c.do(ctx, method, path, body)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, fmt.Errorf("pad session: response: %w", err)
	}
	if resp.StatusCode == http.StatusUnauthorized {
		return nil, fmt.Errorf("%w: %s", ErrUnauthorized, strings.TrimSpace(string(data)))
	}
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		var out struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &out) == nil && out.Error != "" {
			return nil, &SavedError{Status: resp.StatusCode, Code: out.Error}
		}
		return nil, fmt.Errorf("pad session: %s: %s", resp.Status, strings.TrimSpace(string(data)))
	}
	if len(strings.TrimSpace(string(data))) == 0 {
		return json.RawMessage("null"), nil
	}
	if !json.Valid(data) {
		return nil, fmt.Errorf("pad session: %s %s: response is not JSON", method, path)
	}
	return json.RawMessage(data), nil
}
