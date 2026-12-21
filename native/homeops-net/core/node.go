package core

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net"
	"net/http"
	"sync"

	"tailscale.com/tsnet"
)

// Config describes one tunnel node.
type Config struct {
	StateDir string // node identity and state (required)
	Hostname string // name on the tailnet
	AuthKey  string // single-use pre-auth key, first start only
	Target   string // server host:port on the tailnet (required)
}

// Endpoint is what the app connects to.
type Endpoint struct {
	Listen string `json:"listen"` // 127.0.0.1:PORT
	Token  string `json:"token"`  // required in TokenHeader
}

// Node is a running tunnel. Stop is safe to call more than once.
type Node struct {
	srv  *tsnet.Server
	ln   net.Listener
	http *http.Server
	once sync.Once
	End  Endpoint
}

// Start joins the tailnet and serves the loopback proxy.
func Start(c Config) (*Node, error) {
	if c.StateDir == "" || c.Target == "" {
		return nil, errors.New("state dir and target are required")
	}
	if c.Hostname == "" {
		c.Hostname = "homeops-client"
	}
	srv := &tsnet.Server{Dir: c.StateDir, Hostname: c.Hostname, AuthKey: c.AuthKey}
	raw := make([]byte, 24)
	if _, err := rand.Read(raw); err != nil {
		return nil, err
	}
	token := hex.EncodeToString(raw)
	host := c.Target
	if h, _, err := net.SplitHostPort(c.Target); err == nil {
		host = h
	}
	handler, err := NewProxy(c.Target, token, srv.Dial, host, nil)
	if err != nil {
		return nil, err
	}
	// Loopback only, random port.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	n := &Node{srv: srv, ln: ln, http: &http.Server{Handler: handler}}
	n.End = Endpoint{Listen: ln.Addr().String(), Token: token}
	go n.http.Serve(ln)
	return n, nil
}

// Stop shuts the proxy and leaves the tailnet.
func (n *Node) Stop() {
	n.once.Do(func() {
		n.http.Close()
		n.ln.Close()
		n.srv.Close()
	})
}
