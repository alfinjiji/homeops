// Package homeopsnet is the gomobile entry point (Android AAR). Only simple
// types cross the boundary; the endpoint is returned as one JSON string.
package homeopsnet

import (
	"encoding/json"
	"sync"

	"github.com/alfinjiji/homeops/native/homeops-net/core"
)

var (
	mu   sync.Mutex
	node *core.Node
)

// Start joins the tailnet (or returns the running endpoint) and returns
// {"listen":"127.0.0.1:PORT","token":"..."}.
func Start(stateDir, hostname, authKey, target string) (string, error) {
	mu.Lock()
	defer mu.Unlock()
	if node == nil {
		n, err := core.Start(core.Config{StateDir: stateDir, Hostname: hostname, AuthKey: authKey, Target: target})
		if err != nil {
			return "", err
		}
		node = n
	}
	b, err := json.Marshal(node.End)
	return string(b), err
}

// Stop shuts the tunnel down. Safe to call when not running.
func Stop() {
	mu.Lock()
	defer mu.Unlock()
	if node != nil {
		node.Stop()
		node = nil
	}
}
