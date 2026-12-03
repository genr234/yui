package handlers

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"kiosk/controller/internal/pad/apps"
	"kiosk/controller/internal/pad/session"
)

// Saved sessions (session tickets). The overlay lists them in Jump back in,
// looks one up from a ticket the kiosk camera read, and brings one back:
// `sessions.restore` starts phone play if needed and lets the saved players'
// tickets join as themselves. Apps save through ctx.sessions, which the
// overlay checks for the `sessions` permission; here the app must also hold
// the phones (the input hub's app layer), since it saves their players.

const savedSessionsTimeout = 20 * time.Second

func SavedSessionCommands() []Command {
	return []Command{
		sessionsListCommand{},
		sessionsGetCommand{},
		sessionsTicketCommand{},
		sessionsForgetCommand{},
		sessionsSaveCommand{},
		sessionsRestoreCommand{},
		sessionsRestoreEndCommand{},
		sessionsClaimCommand{},
	}
}

// savedSessions is the account's saved sessions, or an error when the kiosk
// has no account.
func (r *Registry) savedSessions() (*session.SavedSessions, error) {
	cfg, account, ok := r.refreshedAccount()
	if !ok || cfg.ServerURL == "" || account.DeviceToken == "" {
		return nil, errors.New("not_connected: connect this kiosk to an account to save sessions")
	}
	return session.NewSavedSessions(cfg.ServerURL, account.DeviceToken), nil
}

// savedError puts Rails's code first in the message, so the overlay can tell
// them apart ("other_account: …").
func savedError(err error) error {
	var saved *session.SavedError
	if !errors.As(err, &saved) {
		return err
	}
	switch saved.Code {
	case "not_found":
		return errors.New("not_found: that ticket or session doesn't exist any more")
	case "other_account":
		return errors.New("other_account: that ticket belongs to another account's kiosk")
	default:
		return errors.New(saved.Code)
	}
}

func savedContext() (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), savedSessionsTimeout)
}

type savedIDParams struct {
	ID    string `json:"id"`
	AppID string `json:"app_id"`
	Limit int    `json:"limit"`
	Token string `json:"token"`
}

type sessionsListCommand struct{}

func (sessionsListCommand) Name() string { return "sessions.list" }
func (sessionsListCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p savedIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	saved, err := r.savedSessions()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	list, err := saved.List(ctx, p.AppID, p.Limit)
	return list, savedError(err)
}

type sessionsGetCommand struct{}

func (sessionsGetCommand) Name() string { return "sessions.get" }
func (sessionsGetCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p savedIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.ID == "" {
		return nil, errors.New("id is required")
	}
	saved, err := r.savedSessions()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	one, err := saved.Get(ctx, p.ID)
	return one, savedError(err)
}

type sessionsTicketCommand struct{}

func (sessionsTicketCommand) Name() string { return "sessions.ticket" }
func (sessionsTicketCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p savedIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if strings.TrimSpace(p.Token) == "" {
		return nil, errors.New("token is required")
	}
	saved, err := r.savedSessions()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	one, err := saved.Ticket(ctx, strings.TrimSpace(p.Token))
	return one, savedError(err)
}

type sessionsForgetCommand struct{}

func (sessionsForgetCommand) Name() string { return "sessions.forget" }
func (sessionsForgetCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p savedIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.ID == "" {
		return nil, errors.New("id is required")
	}
	saved, err := r.savedSessions()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	if err := saved.Delete(ctx, p.ID); err != nil {
		return nil, savedError(err)
	}
	r.Emit("sessions.changed", map[string]string{"id": p.ID})
	return map[string]bool{"ok": true}, nil
}

type sessionsSaveCommand struct{}

func (sessionsSaveCommand) Name() string { return "sessions.save" }
func (sessionsSaveCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p struct {
		AppID string `json:"app_id"`
	}
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.AppID == "" {
		return nil, errors.New("app_id is required")
	}
	if ctl := r.padControllersIfStarted(); ctl == nil || !ctl.Owns(p.AppID) {
		return nil, apps.ErrNotOwner
	}
	mgr, err := r.activePad()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	saved, err := mgr.SaveSession(ctx, params)
	if err != nil {
		return nil, savedError(err)
	}
	r.Emit("sessions.changed", map[string]string{"app_id": p.AppID})
	return saved, nil
}

type sessionsRestoreCommand struct{}

func (sessionsRestoreCommand) Name() string { return "sessions.restore" }
func (sessionsRestoreCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p savedIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.ID == "" {
		return nil, errors.New("id is required")
	}
	// The players come back on their phones, so phone play has to be on.
	if _, err := r.activePad(); err != nil {
		if _, err := r.startPadSession(); err != nil {
			return nil, err
		}
	}
	mgr, err := r.activePad()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	saved, err := mgr.RestoreSession(ctx, p.ID)
	if err != nil {
		return nil, savedError(err)
	}
	return map[string]any{"saved": saved, "pad": mgr.Snapshot()}, nil
}

type sessionsRestoreEndCommand struct{}

func (sessionsRestoreEndCommand) Name() string { return "sessions.restore.end" }
func (sessionsRestoreEndCommand) Handle(r *Registry, _ json.RawMessage) (any, error) {
	mgr, err := r.activePad()
	if err != nil {
		// No play session: nothing is being restored.
		return map[string]bool{"ok": true}, nil
	}
	ctx, cancel := savedContext()
	defer cancel()
	if err := mgr.EndRestore(ctx); err != nil {
		return nil, savedError(err)
	}
	return map[string]bool{"ok": true}, nil
}

type sessionsClaimCommand struct{}

func (sessionsClaimCommand) Name() string { return "sessions.claim" }
func (sessionsClaimCommand) Handle(r *Registry, params json.RawMessage) (any, error) {
	var p struct {
		PlayerID string `json:"player_id"`
		TicketID string `json:"ticket_id"`
	}
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.PlayerID == "" || p.TicketID == "" {
		return nil, errors.New("player_id and ticket_id are required")
	}
	mgr, err := r.activePad()
	if err != nil {
		return nil, err
	}
	ctx, cancel := savedContext()
	defer cancel()
	if err := mgr.ClaimTicket(ctx, p.PlayerID, p.TicketID); err != nil {
		return nil, savedError(err)
	}
	return mgr.Snapshot(), nil
}
