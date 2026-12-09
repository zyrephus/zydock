package main

import (
	"sync"
	"time"
)

// SessionState represents what Claude Code is currently doing.
type SessionState string

const (
	StateDisconnected      SessionState = "disconnected"
	StateIdle              SessionState = "idle"
	StateThinking          SessionState = "thinking"
	StateToolActive        SessionState = "tool_active"
	StateWaitingPermission SessionState = "waiting_permission"
)

// Session tracks the current state of a single agent session.
type Session struct {
	ID        string       `json:"session_id"`
	Agent     string       `json:"agent,omitempty"`
	State     SessionState `json:"state"`
	ToolName  string       `json:"tool,omitempty"`
	CWD       string       `json:"cwd,omitempty"`
	UpdatedAt time.Time    `json:"updated_at"`
}

// StateUpdate is the JSON payload we broadcast to WebSocket clients.
type StateUpdate struct {
	SessionID string       `json:"session_id"`
	Agent     string       `json:"agent,omitempty"`
	State     SessionState `json:"state"`
	ToolName  string       `json:"tool,omitempty"`
	CWD       string       `json:"cwd,omitempty"`
	Timestamp int64        `json:"ts"`
}

// NormalizedEvent is the agent-agnostic event produced by server adapters.
type NormalizedEvent struct {
	Agent            string
	EventName        string
	SessionID        string
	ToolName         string
	NotificationType string
	CWD              string
}

// StateManager holds all active sessions and notifies listeners on changes.
type StateManager struct {
	mu        sync.RWMutex
	sessions  map[string]*Session
	claimedBy map[string]string // raw session_id -> non-claude agent (prevents Grok compat dupes)
	onChange  func(StateUpdate)
}

func NewStateManager(onChange func(StateUpdate)) *StateManager {
	return &StateManager{
		sessions:  make(map[string]*Session),
		claimedBy: make(map[string]string),
		onChange:  onChange,
	}
}

// HandleEvent processes a normalized hook event and updates session state.
func (sm *StateManager) HandleEvent(event NormalizedEvent) {
	sm.mu.Lock()
	defer sm.mu.Unlock()

	agent := event.Agent
	if agent == "" {
		agent = "claude"
	}

	rawID := event.SessionID
	if rawID == "" {
		rawID = "default"
	}

	// Deduplicate Grok's Claude Code compatibility layer: Grok also executes
	// hooks from ~/.claude/settings.json using the same raw session_id. Once
	// Grok claims a raw session ID, ignore duplicate claude events for it and
	// evict any claude ghost session that arrived milliseconds earlier.
	if rawID != "default" {
		if agent == "claude" {
			if sm.claimedBy[rawID] == "grok" {
				return
			}
		} else if agent == "grok" {
			sm.claimedBy[rawID] = "grok"
			ghostID := "claude:" + rawID
			if ghost, hasGhost := sm.sessions[ghostID]; hasGhost {
				cwd := ghost.CWD
				delete(sm.sessions, ghostID)
				sm.onChange(StateUpdate{
					SessionID: ghostID,
					Agent:     "claude",
					State:     StateDisconnected,
					CWD:       cwd,
					Timestamp: time.Now().UnixMilli(),
				})
			}
		}
	}

	// Namespace by agent so IDs from different tools never collide.
	sessionID := agent + ":" + rawID

	if event.EventName == "SessionEnd" {
		if session, exists := sm.sessions[sessionID]; exists {
			cwd := session.CWD
			delete(sm.sessions, sessionID)
			sm.onChange(StateUpdate{
				SessionID: sessionID,
				Agent:     agent,
				State:     StateDisconnected,
				CWD:       cwd,
				Timestamp: time.Now().UnixMilli(),
			})
		}
		return
	}

	session, exists := sm.sessions[sessionID]
	if !exists {
		session = &Session{
			ID:    sessionID,
			Agent: agent,
			State: StateDisconnected,
		}
		sm.sessions[sessionID] = session
	}

	// Update CWD if provided (only sent on some events)
	if event.CWD != "" {
		session.CWD = event.CWD
	}

	var newState SessionState
	var toolName string

	switch event.EventName {
	case "SessionStart":
		newState = StateIdle

	case "UserPromptSubmit", "PreInvocation":
		newState = StateThinking

	case "PreToolUse":
		newState = StateToolActive
		toolName = event.ToolName

	case "PostToolUse", "PostToolUseFailure", "PostInvocation", "PermissionDenied":
		// Tool finished or was denied; the agent continues processing.
		newState = StateThinking

	case "PermissionRequest":
		// Codex CLI fires PermissionRequest when awaiting user approval.
		newState = StateWaitingPermission

	case "Notification":
		if event.NotificationType == "permission_prompt" {
			newState = StateWaitingPermission
		} else {
			// Other notification types don't change state
			return
		}

	case "Stop", "StopFailure", "Interrupt":
		newState = StateIdle

	case "SessionEnd":
		cwd := session.CWD
		delete(sm.sessions, sessionID)
		sm.onChange(StateUpdate{
			SessionID: sessionID,
			Agent:     agent,
			State:     StateDisconnected,
			CWD:       cwd,
			Timestamp: time.Now().UnixMilli(),
		})
		return

	default:
		return
	}

	now := time.Now()
	session.UpdatedAt = now

	// Only broadcast if state actually changed
	if session.State == newState && session.ToolName == toolName {
		return
	}

	session.State = newState
	session.ToolName = toolName

	sm.onChange(StateUpdate{
		SessionID: sessionID,
		Agent:     agent,
		State:     newState,
		ToolName:  toolName,
		CWD:       session.CWD,
		Timestamp: now.UnixMilli(),
	})
}

// ReapStale removes sessions that have not emitted events within their TTL.
// This cleans up agents without a SessionEnd hook (e.g. Antigravity) or
// sessions whose CLI exited unexpectedly.
func (sm *StateManager) ReapStale(now time.Time, idleTTL, activeTTL time.Duration) {
	sm.mu.Lock()
	var expired []StateUpdate
	for id, s := range sm.sessions {
		ttl := activeTTL
		if s.State == StateIdle {
			ttl = idleTTL
		}
		if now.Sub(s.UpdatedAt) >= ttl {
			expired = append(expired, StateUpdate{
				SessionID: id,
				Agent:     s.Agent,
				State:     StateDisconnected,
				CWD:       s.CWD,
				Timestamp: now.UnixMilli(),
			})
			delete(sm.sessions, id)
		}
	}
	sm.mu.Unlock()

	for _, upd := range expired {
		sm.onChange(upd)
	}
}

// StartReaper runs a periodic background sweep for stale sessions.
func (sm *StateManager) StartReaper(interval, idleTTL, activeTTL time.Duration) {
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for now := range ticker.C {
			sm.ReapStale(now, idleTTL, activeTTL)
		}
	}()
}

// GetSessions returns a snapshot of all active sessions.
func (sm *StateManager) GetSessions() []Session {
	sm.mu.RLock()
	defer sm.mu.RUnlock()

	sessions := make([]Session, 0, len(sm.sessions))
	for _, s := range sm.sessions {
		sessions = append(sessions, *s)
	}
	return sessions
}
