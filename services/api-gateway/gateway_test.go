package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func fixture(t *testing.T, h http.HandlerFunc, limit int, deadline time.Duration) *gateway {
	t.Helper()
	s := httptest.NewServer(h)
	t.Cleanup(s.Close)
	g, err := newGateway(s.URL, limit, deadline)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(g.client.CloseIdleConnections)
	return g
}

func send(g *gateway, method, path string, bearer bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, nil)
	if bearer {
		r.Header.Set("Authorization", "Bearer fixture.token")
	}
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	return w
}

func TestOriginValidation(t *testing.T) {
	for _, origin := range []string{"", "http://example.test:80", "http://localhost:8000", "https://127.0.0.1:8000", "http://127.0.0.1", "http://127.0.0.1:0", "http://user@127.0.0.1:8000", "http://127.0.0.1:8000/a", "http://127.0.0.1:8000?x=1", "http://127.0.0.1:8000#x"} {
		if _, err := newGateway(origin, 1, time.Second); err == nil {
			t.Fatalf("accepted invalid origin %q", origin)
		}
	}
	for _, origin := range []string{"http://127.0.0.1:8000", "http://[::1]:8000/"} {
		if _, err := newGateway(origin, 1, time.Second); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := newGateway("http://127.0.0.1:8000", 0, time.Second); err == nil {
		t.Fatal("accepted zero concurrency")
	}
}

func TestHealthAndReadiness(t *testing.T) {
	g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/ready" || r.Header.Get("Authorization") != "" {
			t.Error("unexpected readiness upstream request")
		}
		w.WriteHeader(200)
	}, 1, time.Second)
	for _, path := range []string{"/health", "/ready"} {
		if w := send(g, "GET", path, false); w.Code != 200 {
			t.Fatalf("%s: %d", path, w.Code)
		}
	}
}

func TestCallerOnlyAndExactRoutes(t *testing.T) {
	var calls atomic.Int32
	g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Header.Get("Authorization") != "Bearer fixture.token" || r.Header.Get("Cookie") != "" || r.Header.Get("X-User-ID") != "" || r.Header.Get("X-Forwarded-For") != "" {
			t.Error("caller boundary violated")
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Set-Cookie", "unexpected=1")
		_, _ = w.Write([]byte(`{"data":[]}`))
	}, 1, time.Second)
	r := httptest.NewRequest("GET", "/v1/profile", nil)
	r.Header.Set("Authorization", "Bearer fixture.token")
	r.Header.Set("Cookie", "browser=session")
	r.Header.Set("X-User-ID", "forged")
	r.Header.Set("X-Forwarded-For", "forged")
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Code != 200 || w.Header().Get("Set-Cookie") != "" || w.Header().Get("Cache-Control") != "no-store" || w.Body.String() != `{"data":[]}` {
		t.Fatal("unexpected read response")
	}
	cases := []struct {
		method, path string
		auth         bool
		status       int
	}{
		{"GET", "/v1/workspaces", false, 401},
		{"POST", "/v1/profile", true, 405},
		{"GET", "/v1/profile?other=1", true, 400},
		{"GET", "/v1/%70rofile", true, 400},
		{"GET", "/v1/internal/catalog/gemini", true, 404},
		{"GET", "/v1/workspaces/not-a-uuid", true, 404},
		{"GET", "/v1/workspaces/12345678-1234-1234-1234-123456789abc/members", true, 200},
	}
	for _, c := range cases {
		if w := send(g, c.method, c.path, c.auth); w.Code != c.status {
			t.Fatalf("%s %s: got %d want %d", c.method, c.path, w.Code, c.status)
		}
	}
	if calls.Load() != 2 {
		t.Fatalf("unexpected upstream calls: %d", calls.Load())
	}
}

func TestDenialRedirectAndResponseBounds(t *testing.T) {
	for _, c := range []struct {
		status int
		media  string
		body   string
		want   int
	}{
		{401, "application/json", `{"secret":"fixture"}`, 401},
		{403, "application/json", `{"secret":"fixture"}`, 403},
		{302, "text/plain", "fixture", 502},
		{200, "text/html", "fixture", 502},
		{200, "application/json", "not json fixture", 502},
		{200, "application/json", strings.Repeat("x", maxResponse+1), 502},
	} {
		g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", c.media)
			if c.status == 302 {
				w.Header().Set("Location", "/v1/profile")
			}
			w.WriteHeader(c.status)
			_, _ = w.Write([]byte(c.body))
		}, 1, time.Second)
		w := send(g, "GET", "/v1/profile", true)
		if w.Code != c.want || strings.Contains(w.Body.String(), "fixture") || w.Header().Get("Location") != "" {
			t.Fatalf("unsafe result for %d: %d", c.status, w.Code)
		}
	}
}

func TestConcurrencyAndDeadline(t *testing.T) {
	started := make(chan struct{})
	g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
	}, 1, 250*time.Millisecond)
	first := make(chan int, 1)
	go func() { first <- send(g, "GET", "/v1/profile", true).Code }()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("upstream did not start")
	}
	if w := send(g, "GET", "/v1/workspaces", true); w.Code != 503 {
		t.Fatalf("capacity not enforced: %d", w.Code)
	}
	select {
	case status := <-first:
		if status != 503 {
			t.Fatalf("deadline result %d", status)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("deadline not enforced")
	}
}
