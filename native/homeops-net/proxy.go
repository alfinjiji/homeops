// Package main is homeops-net: an embedded Tailscale node (tsnet) that exposes
// the HomeOps server on a loopback port for the app. It joins the tailnet by
// itself, so no Tailscale app or system VPN is needed on the device.
package main

import (
	"context"
	"crypto/subtle"
	"crypto/tls"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
)

// TokenHeader carries the per-launch secret that only the app knows. Without
// it any local process could ride the tunnel.
const TokenHeader = "X-HomeOps-Net-Token"

// DialFunc opens a connection through the tunnel.
type DialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

// NewProxy returns a reverse proxy to https://target that dials through dial
// and rejects every request lacking the token. The target's TLS name is the
// tailnet host, so certificates validate normally.
// tlsCfg is nil in production (system roots); tests pass a custom pool.
func NewProxy(target string, token string, dial DialFunc, tlsHost string, tlsCfg *tls.Config) (http.Handler, error) {
	u, err := url.Parse("https://" + target)
	if err != nil {
		return nil, err
	}
	rp := httputil.NewSingleHostReverseProxy(u)
	rp.Transport = &http.Transport{
		DialContext:     dial,
		TLSClientConfig: tlsCfg,
	}
	director := rp.Director
	rp.Director = func(r *http.Request) {
		director(r)
		r.Host = tlsHost
		r.Header.Del(TokenHeader) // never forwarded to the server
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got := r.Header.Get(TokenHeader)
		if token == "" || subtle.ConstantTimeCompare([]byte(got), []byte(token)) != 1 {
			http.Error(w, `{"code":"forbidden","message":"missing tunnel token"}`, http.StatusForbidden)
			return
		}
		rp.ServeHTTP(w, r)
	}), nil
}
