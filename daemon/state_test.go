package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestMultiAgentNormalizationAndConcurrency(t *testing.T) {
	var updates []StateUpdate
	sm := NewStateManager(func(u StateUpdate) {
		updates = append(updates, u)
	})
	es := NewEventServer(sm)

	post := func(path, body string) {
		t.Helper()
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewBufferString(body))
		rec := httptest.NewRecorder()
		es.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("POST %s returned %d: %s", path, rec.Code, rec.Body.String())
		}
	}

	// All 4 agents simultaneously — each uses its own session ID (and claude/codex/antigravity
	// can even share raw IDs without colliding).
	post("/events/claude", `{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/work/claude-proj"}`)
	post("/events/codex", `{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/codex-proj"}`)
	post("/events/grok", `{"hookEventName":"PreToolUse","sessionId":"grok-s1","toolName":"Bash","workspaceRoot":"/work/grok-proj"}`)
	post("/events/antigravity", `{"hookEventName":"PreToolUse","conversationId":"s1","toolCall":{"name":"run_command"},"workspacePaths":["/work/agy-proj"]}`)

	sessions := sm.GetSessions()
	if len(sessions) != 4 {
		t.Fatalf("expected 4 concurrent sessions, got %d: %+v", len(sessions), sessions)
	}

	byID := make(map[string]Session)
	for _, s := range sessions {
		byID[s.ID] = s
	}

	if s := byID["claude:s1"]; s.Agent != "claude" || s.State != StateThinking || s.CWD != "/work/claude-proj" {
		t.Errorf("unexpected claude session: %+v", s)
	}
	if s := byID["codex:s1"]; s.Agent != "codex" || s.State != StateWaitingPermission || s.CWD != "/work/codex-proj" {
		t.Errorf("unexpected codex session: %+v", s)
	}
	if s := byID["grok:grok-s1"]; s.Agent != "grok" || s.State != StateToolActive || s.ToolName != "Bash" || s.CWD != "/work/grok-proj" {
		t.Errorf("unexpected grok session: %+v", s)
	}
	if s := byID["antigravity:s1"]; s.Agent != "antigravity" || s.State != StateToolActive || s.ToolName != "run_command" || s.CWD != "/work/agy-proj" {
		t.Errorf("unexpected antigravity session: %+v", s)
	}

	// Grok compat layer hitting /events/claude with camelCase sessionId should
	// route to grok:grok-s1 and NOT create a ghost claude session.
	prevUpdates := len(updates)
	post("/events/claude", `{"hookEventName":"PreToolUse","sessionId":"grok-s1","toolName":"Bash"}`)
	if len(sm.GetSessions()) != 4 {
		t.Fatalf("expected 4 sessions after grok compat duplicate, got %d", len(sm.GetSessions()))
	}
	if len(updates) != prevUpdates {
		t.Errorf("expected duplicate grok compat event to be deduplicated, got %d new updates", len(updates)-prevUpdates)
	}

	// Antigravity PreInvocation -> Stop transition
	post("/events/antigravity", `{"hookEventName":"PreInvocation","conversationId":"s1"}`)
	post("/events/antigravity", `{"hookEventName":"Stop","conversationId":"s1"}`)
	for _, s := range sm.GetSessions() {
		if s.ID == "antigravity:s1" && s.State != StateIdle {
			t.Errorf("expected antigravity:s1 to be idle after Stop, got %s", s.State)
		}
	}
}

func TestStaleSessionReaper(t *testing.T) {
	var disconnected []string
	sm := NewStateManager(func(u StateUpdate) {
		if u.State == StateDisconnected {
			disconnected = append(disconnected, u.SessionID)
		}
	})

	sm.HandleEvent(NormalizedEvent{
		Agent:     "antigravity",
		EventName: "Stop",
		SessionID: "conv-1",
		CWD:       "/work/app",
	})
	sm.HandleEvent(NormalizedEvent{
		Agent:     "codex",
		EventName: "PreToolUse",
		SessionID: "codex-1",
		ToolName:  "Bash",
	})

	// Advance time by 35 minutes: idle antigravity session should be reaped, active codex kept.
	future := time.Now().Add(35 * time.Minute)
	sm.ReapStale(future, 30*time.Minute, 2*time.Hour)

	if len(disconnected) != 1 || disconnected[0] != "antigravity:conv-1" {
		t.Fatalf("expected antigravity:conv-1 to be reaped, got %v", disconnected)
	}
	if len(sm.GetSessions()) != 1 {
		t.Fatalf("expected 1 remaining session, got %d", len(sm.GetSessions()))
	}
}

func TestGrokSnakeCaseCompatDeduplication(t *testing.T) {
	var updates []StateUpdate
	sm := NewStateManager(func(u StateUpdate) {
		updates = append(updates, u)
	})
	es := NewEventServer(sm)

	post := func(path, body string) {
		t.Helper()
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewBufferString(body))
		rec := httptest.NewRecorder()
		es.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("POST %s returned %d", path, rec.Code)
		}
	}

	// Simulate Grok firing Claude's hook first (with snake_case), then Grok's own hook with the same UUID.
	uuid := "774cc758-8fae-42b3-b55a-4b6ef27066bd"
	post("/events/claude", `{"hook_event_name":"SessionStart","session_id":"`+uuid+`","cwd":"/work/zydock"}`)
	post("/events/grok", `{"hook_event_name":"SessionStart","session_id":"`+uuid+`","cwd":"/work/zydock"}`)

	// Subsequent Claude-compat event for the same UUID must be ignored.
	post("/events/claude", `{"hook_event_name":"UserPromptSubmit","session_id":"`+uuid+`"}`)

	sessions := sm.GetSessions()
	if len(sessions) != 1 {
		t.Fatalf("expected 1 session (grok only), got %d: %+v", len(sessions), sessions)
	}
	if sessions[0].ID != "grok:"+uuid || sessions[0].Agent != "grok" {
		t.Fatalf("unexpected session: %+v", sessions[0])
	}
}
