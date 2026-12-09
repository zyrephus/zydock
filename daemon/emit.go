package main

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"
)

const (
	emitMaxBytes = 1 << 20 // 1 MiB safety cap
	emitTimeout  = 200 * time.Millisecond
)

// runEmit forwards a hook payload from stdin to the local zydockd HTTP server
// and immediately prints `{}` to stdout so synchronous command hooks (such as
// Antigravity's hooks.json) never block or override tool permission decisions.
func runEmit(agent string) {
	body, err := io.ReadAll(io.LimitReader(os.Stdin, emitMaxBytes))
	if err == nil && len(bytes.TrimSpace(body)) > 0 {
		client := &http.Client{Timeout: emitTimeout}
		url := fmt.Sprintf("http://127.0.0.1:6767/events/%s", agent)
		resp, reqErr := client.Post(url, "application/json", bytes.NewReader(body))
		if reqErr == nil {
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}
	}
	// Always fail open with an empty JSON object.
	fmt.Fprintln(os.Stdout, "{}")
}
