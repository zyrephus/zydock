package main

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
	"time"
)

func main() {
	// Fast CLI shim mode for command-based hooks (e.g. `zydockd emit antigravity`).
	if len(os.Args) >= 3 && os.Args[1] == "emit" {
		runEmit(os.Args[2])
		return
	}

	log.Println("zydockd starting...")

	// Create the hub first (we need it for the onChange callback)
	var hub *Hub

	// State manager broadcasts changes to the WebSocket hub
	state := NewStateManager(func(update StateUpdate) {
		hub.Broadcast(update)
	})
	state.StartReaper(time.Minute, 30*time.Minute, 2*time.Hour)

	hub = NewHub(state)
	eventServer := NewEventServer(state)

	collector := NewMetricsCollector()

	// --- HTTP server on :SIX SEVEN SIX SEVEN (receives agent hook events) ---
	hookMux := http.NewServeMux()
	hookMux.Handle("/events", eventServer)
	hookMux.Handle("/events/", eventServer)
	hookMux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("ok"))
	})
	hookMux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
		sessions := state.GetSessions()
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(sessions)
	})

	hookMux.HandleFunc("/metrics", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(collector.Snapshot())
	})

	go func() {
		log.Println("hook server listening on :6767")
		if err := http.ListenAndServe(":6767", hookMux); err != nil {
			log.Fatalf("hook server error: %v", err)
		}
	}()

	// --- WebSocket server on :6768 (UI clients connect here) ---
	wsMux := http.NewServeMux()
	wsMux.Handle("/ws", hub)

	log.Println("websocket server listening on :6768")
	if err := http.ListenAndServe(":6768", wsMux); err != nil {
		log.Fatalf("ws server error: %v", err)
	}
}
