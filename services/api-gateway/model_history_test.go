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

func TestObjectiveReviewAllowsOnlyScopedLookups(t *testing.T) {
	var calls atomic.Int32
	g := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		raw, _ := io.ReadAll(r.Body)
		if strings.Contains(string(raw), "cancel") || r.Header.Get("Authorization") != "Bearer fixture.token" {
			t.Error("unexpected objective request")
		}
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"items":[]}`)
	}, 1, time.Second)
	const objectives = "/v1/intelligence/objectives"
	const summary = "/v1/aai/deliverables"
	const availability = "/v1/aai/availability"
	const query = `{"workspace_id":"w","id":"i","operation":`
	for _, c := range []struct {
		path, body string
		enabled    bool
		want       int
	}{
		{objectives, query + `"read"}`, true, 200},
		{objectives, query + `"plans"}`, true, 200},
		{objectives, query + `"cancel","operation":"read"}`, true, 200},
		{objectives, query + `"cancel"}`, true, 403},
		{objectives, query + `"read","extra":"unsafe"}`, true, 403},
		{objectives, query + `"read"}`, false, 404},
		{summary, `{"objective_id":"i","workspace_id":"w","version":1}`, true, 200},
		{summary, `{}`, false, 404},
		{availability, `{"workspace_id":"22222222-2222-4222-8222-222222222222"}`, true, 200},
		{availability, `{}`, false, 404},
		{"/v1/aai/artifacts", `{"operation":"publish"}`, true, 405},
	} {
		g.allowWrites, g.allowLocalAI = true, c.enabled
		r := httptest.NewRequest("POST", c.path, strings.NewReader(c.body))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Authorization", "Bearer fixture.token")
		w := httptest.NewRecorder()
		g.ServeHTTP(w, r)
		if w.Code != c.want {
			t.Errorf("review %+v returned %d", c, w.Code)
		}
	}
	if calls.Load() != 5 {
		t.Fatalf("forwarded %d requests", calls.Load())
	}
}
