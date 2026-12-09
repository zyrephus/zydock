package main

import (
	"encoding/json"
	"io"
	"log"
	"net/http"
	"strings"
)

// RawHookPayload accepts hook JSON from Claude Code, Codex CLI, Grok CLI, and Antigravity.
// Unknown fields are ignored.
type RawHookPayload struct {
	// snake_case (Claude Code, Codex CLI)
	HookEventNameSnake    string `json:"hook_event_name"`
	SessionIDSnake        string `json:"session_id"`
	ToolNameSnake         string `json:"tool_name"`
	NotificationTypeSnake string `json:"notification_type"`

	// camelCase (Grok CLI, Antigravity)
	HookEventNameCamel    string   `json:"hookEventName"`
	SessionIDCamel        string   `json:"sessionId"`
	ConversationID        string   `json:"conversationId"`
	ToolNameCamel         string   `json:"toolName"`
	NotificationTypeCamel string   `json:"notificationType"`
	WorkspaceRoot         string   `json:"workspaceRoot"`
	WorkspacePaths        []string `json:"workspacePaths"`

	// Antigravity nested toolCall object
	ToolCall *struct {
		Name string `json:"name"`
	} `json:"toolCall"`

	// Shared
	CWD string `json:"cwd"`
}

// EventServer handles incoming hook HTTP requests on /events and /events/{agent}.
type EventServer struct {
	state *StateManager
}

func NewEventServer(state *StateManager) *EventServer {
	return &EventServer{state: state}
}

// ServeHTTP handles POST /events and POST /events/{agent}.
func (es *EventServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	body, err := io.ReadAll(r.Body)
	if err != nil {
		http.Error(w, "failed to read body", http.StatusBadRequest)
		return
	}
	defer r.Body.Close()

	var raw RawHookPayload
	if err := json.Unmarshal(body, &raw); err != nil {
		http.Error(w, "invalid JSON", http.StatusBadRequest)
		return
	}

	routeAgent := agentFromPath(r.URL.Path)
	event := normalizePayload(routeAgent, raw)

	log.Printf("event: agent=%s name=%s session=%s tool=%s", event.Agent, event.EventName, event.SessionID, event.ToolName)

	// Process the event (updates state and broadcasts to WebSocket clients)
	es.state.HandleEvent(event)

	// Respond 200 immediately — hooks have timeouts, don't make them wait
	w.WriteHeader(http.StatusOK)
}

func agentFromPath(path string) string {
	trimmed := strings.TrimPrefix(path, "/events")
	trimmed = strings.Trim(trimmed, "/")
	if trimmed == "" {
		return ""
	}
	// Take only the first path segment and normalize to lowercase.
	if idx := strings.IndexByte(trimmed, '/'); idx >= 0 {
		trimmed = trimmed[:idx]
	}
	return strings.ToLower(trimmed)
}

func normalizePayload(routeAgent string, raw RawHookPayload) NormalizedEvent {
	agent := routeAgent

	// Infer or disambiguate agent when hitting /events or /events/claude.
	// Grok CLI has a Claude Code compatibility layer that can fire Claude's
	// hooks with camelCase fields (sessionId/hookEventName); routing those
	// to "grok" prevents duplicate ghost sessions under "claude".
	if agent == "" || agent == "claude" {
		switch {
		case raw.ConversationID != "":
			agent = "antigravity"
		case raw.SessionIDSnake == "" && raw.SessionIDCamel != "":
			agent = "grok"
		default:
			agent = "claude"
		}
	}

	eventName := firstNonEmpty(raw.HookEventNameSnake, raw.HookEventNameCamel)
	sessionID := firstNonEmpty(raw.SessionIDSnake, raw.SessionIDCamel, raw.ConversationID)

	toolName := firstNonEmpty(raw.ToolNameSnake, raw.ToolNameCamel)
	if toolName == "" && raw.ToolCall != nil {
		toolName = raw.ToolCall.Name
	}

	notificationType := firstNonEmpty(raw.NotificationTypeSnake, raw.NotificationTypeCamel)

	cwd := firstNonEmpty(raw.CWD, raw.WorkspaceRoot)
	if cwd == "" && len(raw.WorkspacePaths) > 0 {
		cwd = raw.WorkspacePaths[0]
	}

	return NormalizedEvent{
		Agent:            agent,
		EventName:        eventName,
		SessionID:        sessionID,
		ToolName:         toolName,
		NotificationType: notificationType,
		CWD:              cwd,
	}
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}
