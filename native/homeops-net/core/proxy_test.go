package core

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// start returns a proxy in front of a TLS backend that is reachable only
// through the fake tunnel dialer (which records that it was used).
func start(t *testing.T, token string) (proxy *httptest.Server, dialed *int) {
	t.Helper()
	backend := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(TokenHeader) != "" {
			http.Error(w, "token leaked to server", http.StatusInternalServerError)
			return
		}
		io.WriteString(w, "ok "+r.URL.Path+" auth="+r.Header.Get("Authorization")+" host="+r.Host)
	}))
	t.Cleanup(backend.Close)
	pool := x509.NewCertPool()
	pool.AddCert(backend.Certificate())
	n := 0
	dial := func(ctx context.Context, network, _ string) (net.Conn, error) {
		n++
		return (&net.Dialer{}).DialContext(ctx, network, backend.Listener.Addr().String())
	}
	h, err := NewProxy("example.ts.net:443", token, dial, "example.ts.net",
		&tls.Config{RootCAs: pool, ServerName: "example.com"})
	if err != nil {
		t.Fatal(err)
	}
	p := httptest.NewServer(h)
	t.Cleanup(p.Close)
	return p, &n
}

func get(t *testing.T, url, token string) (int, string) {
	t.Helper()
	req, _ := http.NewRequest("GET", url, nil)
	if token != "" {
		req.Header.Set(TokenHeader, token)
	}
	req.Header.Set("Authorization", "Bearer abc")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return res.StatusCode, string(b)
}

func TestRejectsMissingOrWrongToken(t *testing.T) {
	p, dialed := start(t, "secret")
	for _, tok := range []string{"", "nope", "secre"} {
		if code, _ := get(t, p.URL+"/health", tok); code != http.StatusForbidden {
			t.Fatalf("token %q: got %d, want 403", tok, code)
		}
	}
	if *dialed != 0 {
		t.Fatal("a rejected request must never open a tunnel connection")
	}
}

func TestEmptyServerTokenRejectsEverything(t *testing.T) {
	p, _ := start(t, "")
	if code, _ := get(t, p.URL+"/health", ""); code != http.StatusForbidden {
		t.Fatalf("got %d, want 403", code)
	}
}

func TestForwardsThroughTunnelAndStripsToken(t *testing.T) {
	p, dialed := start(t, "secret")
	code, body := get(t, p.URL+"/media?limit=1", "secret")
	if code != 200 {
		t.Fatalf("got %d: %s", code, body)
	}
	if !strings.Contains(body, "ok /media") || !strings.Contains(body, "auth=Bearer abc") {
		t.Fatalf("unexpected body %q", body)
	}
	if !strings.Contains(body, "host=example.ts.net") {
		t.Fatalf("Host header should be the tailnet name, got %q", body)
	}
	if *dialed == 0 {
		t.Fatal("request did not go through the tunnel dialer")
	}
}
