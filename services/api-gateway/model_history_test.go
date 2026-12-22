package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestModelHistoryRequiresLocalGateAndCaller(t *testing.T) {
	const path = "/v1/autonomous/model-history"
	const body = `{"workspace_id":"22222222-2222-4222-8222-222222222222","id":"11111111-1111-4111-8111-111111111111"}`
	var calls atomic.Int32
	g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		data, err := io.ReadAll(r.Body)
		if err != nil || string(data) != body || r.Method != "POST" || r.URL.Path != path ||
			r.Header.Get("Authorization") != "Bearer fixture.token" || r.Header.Get("Cookie") != "" {
			t.Error("unexpected Core request")
		}
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"run_id":"11111111-1111-4111-8111-111111111111","context_bound":false,"attempts":[]}`)
	}, 1, time.Second)
	for _, c := range []struct {
		writes, local, auth bool
		want                int
	}{
		{false, true, true, 405}, {true, false, true, 404}, {true, true, false, 401}, {true, true, true, 200},
	} {
		g.allowWrites, g.allowLocalAI = c.writes, c.local
		r := httptest.NewRequest("POST", path, strings.NewReader(body))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Cookie", "test=private")
		if c.auth {
			r.Header.Set("Authorization", "Bearer fixture.token")
		}
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		if w.Code != c.want {
			t.Errorf("history gates %+v returned %d", c, w.Code)
		}
	}
	if calls.Load() != 1 {
		t.Fatalf("forwarded %d requests", calls.Load())
	}
}
