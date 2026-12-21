package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"strings"

	"tailscale.com/tsnet"
)

func main() {
	stateDir := flag.String("state-dir", "", "directory for node state (required)")
	hostname := flag.String("hostname", "homeops-client", "name of this node on the tailnet")
	authKey := flag.String("authkey", "", "single-use pre-auth key (first start only)")
	target := flag.String("target", "", "server host:port on the tailnet (required)")
	flag.Parse()
	if *stateDir == "" || *target == "" {
		fmt.Fprintln(os.Stderr, "usage: homeops-net --state-dir DIR --target HOST:443 [--hostname NAME] [--authkey KEY]")
		os.Exit(2)
	}

	srv := &tsnet.Server{Dir: *stateDir, Hostname: *hostname, AuthKey: *authKey, Ephemeral: false}
	defer srv.Close()

	tok := make([]byte, 24)
	if _, err := rand.Read(tok); err != nil {
		fatal(err)
	}
	token := hex.EncodeToString(tok)

	host := *target
	if h, _, err := net.SplitHostPort(*target); err == nil {
		host = h
	}
	handler, err := NewProxy(*target, token, srv.Dial, host, nil)
	if err != nil {
		fatal(err)
	}
	// Loopback only, random port.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fatal(err)
	}
	// The single line the app waits for. Nothing else is written to stdout.
	line, _ := json.Marshal(map[string]string{"listen": ln.Addr().String(), "token": token})
	fmt.Println(string(line))
	if err := http.Serve(ln, handler); err != nil && !strings.Contains(err.Error(), "closed") {
		fatal(err)
	}
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "homeops-net:", err)
	os.Exit(1)
}
