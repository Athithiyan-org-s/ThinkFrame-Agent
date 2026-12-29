package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const maxResponse = 2 * 1024 * 1024

const uuidPattern = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"

var objectiveUUID = regexp.MustCompile("^" + uuidPattern + "$")
var workspaceRoute = regexp.MustCompile("^/v1/workspaces/" + uuidPattern + "(/members|/activity|/usage|/gemini-connection)?$")
var organizationRoute = regexp.MustCompile("^/v1/organizations/" + uuidPattern + "/activity$")
var runRoute = regexp.MustCompile("^/v1/offline/runs/" + uuidPattern + "(/events|/cancel)?$")
var geminiEventsRoute = regexp.MustCompile("^/v1/gemini/chats/" + uuidPattern + "/events$")
var localEventsRoute = regexp.MustCompile("^/v1/local/runs/" + uuidPattern + "/events$")

func eventRoute(path string) bool {
	return (runRoute.MatchString(path) && strings.HasSuffix(path, "/events")) ||
		geminiEventsRoute.MatchString(path) || localEventsRoute.MatchString(path)
}

var geminiConnectionRoute = regexp.MustCompile("^/v1/workspaces/" + uuidPattern + "/gemini-connection$")
var workspaceDetail = regexp.MustCompile("^/v1/workspaces/" + uuidPattern + "$")
var bearerToken = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)

type gateway struct {
	origin                *url.URL
	client                *http.Client
	inFlight              chan struct{}
	deadline              time.Duration
	allowWrites           bool
	allowStreams          bool
	allowLocalAI          bool
	allowGeminiChat       bool
	allowGeminiConnection bool
	mu                    sync.Mutex
	callers               map[[32]byte]int
}

// This transitional ingress is deliberately local-only. It does not grant
// authorization, access credentials, or expose write/inference endpoints.
func localAddress(address string) bool {
	host, port, err := net.SplitHostPort(address)
	if err != nil || (host != "127.0.0.1" && host != "::1") {
		return false
	}
	n, err := strconv.Atoi(port)
	return err == nil && n > 0 && n <= 65535 && strconv.Itoa(n) == port
}

func newGateway(origin string, limit int, deadline time.Duration) (*gateway, error) {
	u, err := url.Parse(origin)
	if err != nil || u.Scheme != "http" || u.User != nil || !localAddress(u.Host) ||
		(u.Path != "" && u.Path != "/") || u.RawPath != "" || u.RawQuery != "" ||
		u.ForceQuery || u.Fragment != "" || u.RawFragment != "" || u.Opaque != "" {
		return nil, errors.New("upstream must be a fixed loopback HTTP origin")
	}
	if limit < 1 || limit > 128 || deadline <= 0 || deadline > 30*time.Second {
		return nil, errors.New("invalid gateway limits")
	}
	transport := &http.Transport{
		DialContext:        (&net.Dialer{Timeout: 2 * time.Second}).DialContext,
		DisableCompression: true, MaxConnsPerHost: limit,
		MaxIdleConns: limit, MaxIdleConnsPerHost: limit,
		IdleConnTimeout: 30 * time.Second, ResponseHeaderTimeout: 125 * time.Second,
	}
	return &gateway{
		origin: u, inFlight: make(chan struct{}, limit), deadline: deadline,
		callers: make(map[[32]byte]int),
		client: &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}},
	}, nil
}

func writeJSON(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

func callerBearer(r *http.Request) (string, bool) {
	values := r.Header.Values("Authorization")
	if len(values) != 1 || !strings.HasPrefix(values[0], "Bearer ") || len(values[0]) > 8192 {
		return "", false
	}
	return values[0], bearerToken.MatchString(strings.TrimPrefix(values[0], "Bearer "))
}

// Limit active calls per bearer without storing tokens. The global semaphore
// bounds the number of retained digests; this is not a billing quota.
func (g *gateway) acquireCaller(auth string) (func(), bool) {
	key := sha256.Sum256([]byte(auth))
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.callers[key] >= 4 {
		return nil, false
	}
	g.callers[key]++
	return func() {
		g.mu.Lock()
		defer g.mu.Unlock()
		if g.callers[key] == 1 {
			delete(g.callers, key)
		} else {
			g.callers[key]--
		}
	}, true
}

func readRoute(path string) bool {
	return path == "/v1/local/status" || path == "/health" || path == "/ready" || path == "/v1/profile" ||
		path == "/v1/workspaces" || path == "/v1/dashboard/summary" ||
		path == "/v1/models/preferences" || path == "/v1/models" || path == "/v1/models/detail" ||
		path == "/v1/offline/threads" || path == "/v1/offline/runs" ||
		workspaceRoute.MatchString(path) || organizationRoute.MatchString(path) ||
		(runRoute.MatchString(path) && !strings.HasSuffix(path, "/cancel")) ||
		geminiEventsRoute.MatchString(path) || localEventsRoute.MatchString(path)
}

func localModelOperation(path string) bool {
	switch path {
	case "/v1/autonomous/model-route", "/v1/autonomous/model-prepare",
		"/v1/autonomous/model-transition", "/v1/autonomous/model-dispatch",
		"/v1/autonomous/model-releases", "/v1/autonomous/model-history",
		"/v1/aai/availability", "/v1/aai/deliverables", "/v1/intelligence/objectives":
		return true
	}
	return false
}

// Decode each key once and rebuild the request from accepted scalars only.
// Saved tool inputs are readable through Core. Permission and run changes
// must stay on the authenticated mutation path.
func objectiveLookup(raw []byte) ([]byte, error) {
	denied := errors.New("objective read only")
	decoder := json.NewDecoder(bytes.NewReader(raw))
	start, err := decoder.Token()
	if err != nil || start != json.Delim('{') {
		return nil, denied
	}
	lookup := make(map[string]any, 4)
	for decoder.More() {
		token, err := decoder.Token()
		key, ok := token.(string)
		if err != nil || !ok || lookup[key] != nil {
			return nil, denied
		}
		switch key {
		case "operation", "id", "workspace_id", "request_id":
			var value string
			if decoder.Decode(&value) != nil || value == "" {
				return nil, denied
			}
			lookup[key] = value
		case "version":
			var version int
			if decoder.Decode(&version) != nil || version < 1 || version > 16 {
				return nil, denied
			}
			lookup[key] = version
		default:
			return nil, denied
		}
	}
	end, err := decoder.Token()
	if err != nil || end != json.Delim('}') || decoder.Decode(new(any)) != io.EOF ||
		lookup["id"] == nil || lookup["workspace_id"] == nil {
		return nil, denied
	}
	switch lookup["operation"] {
	case "read", "plans":
		if lookup["version"] != nil || lookup["request_id"] != nil {
			return nil, denied
		}
	case "clarification_history":
		if lookup["version"] == nil {
			return nil, denied
		}
		for _, key := range []string{"workspace_id", "id", "request_id"} {
			value, ok := lookup[key].(string)
			if !ok || !objectiveUUID.MatchString(value) {
				return nil, denied
			}
		}
	case "review_tools":
		if lookup["version"] == nil || lookup["request_id"] != nil {
			return nil, denied
		}
	default:
		return nil, denied
	}
	return json.Marshal(lookup)
}

func writeRoute(method, path string) bool {
	switch method {
	case http.MethodPost:
		return localModelOperation(path) || path == "/v1/workspaces" || path == "/v1/knowledge" || path == "/v1/knowledge-lifecycle" || path == "/v1/agents" || path == "/v1/local/chat" || path == "/v1/local/chat-stream" || path == "/v1/local/context-chat" || path == "/v1/local/routes" || path == "/v1/intelligence/routes" || path == "/v1/local/runs" || path == "/v1/gemini/routes" || path == "/v1/gemini/chats" || path == "/v1/tools/execute" || path == "/v1/orcid-profile" || path == "/v1/github-profile" || path == "/v1/workspace-statement" || path == "/v1/billing" || path == "/v1/entitlements" || path == "/v1/execution-policy" || path == "/v1/library" || path == "/v1/connectors" || path == "/v1/training" || path == "/v1/workflows" || path == "/v1/workflow-schedules" || path == "/v1/approvals" ||
			path == "/v1/models/preferences" || path == "/v1/offline/threads" || path == "/v1/offline/runs" ||
			geminiConnectionRoute.MatchString(path) || (runRoute.MatchString(path) && strings.HasSuffix(path, "/cancel"))
	case http.MethodPatch:
		return path == "/v1/profile" || workspaceDetail.MatchString(path) ||
			(workspaceRoute.MatchString(path) && strings.HasSuffix(path, "/members"))
	case http.MethodPut:
		return geminiConnectionRoute.MatchString(path)
	case http.MethodDelete:
		return geminiConnectionRoute.MatchString(path) || (workspaceRoute.MatchString(path) && strings.HasSuffix(path, "/members"))
	}
	return false
}

func captionAppendBody(method, path string, raw []byte) bool {
	if method != http.MethodPost || path != "/v1/workflows" {
		return false
	}
	var command struct {
		Operation string `json:"operation"`
		Action    string `json:"action"`
	}
	return json.Unmarshal(raw, &command) == nil && command.Operation == "caption_revisions" && command.Action == "append"
}

func bodyLimit(method, path string) int {
	if method == http.MethodPost {
		switch path {
		case "/v1/workflows":
			return 1024 * 1024
		case "/v1/local/chat-stream":
			return 735000
		}
	}
	return 128 * 1024
}

func extendedBody(method, path string, raw []byte) bool {
	if method == http.MethodPost && path == "/v1/local/chat-stream" {
		var request struct {
			Image string `json:"image"`
		}
		return json.Unmarshal(raw, &request) == nil && len(request.Image) >= 4 && len(request.Image) <= 700000
	}
	return captionAppendBody(method, path, raw)
}

// Consume one JSON value without collapsing repeated object members. This
// also catches equivalent escaped keys before request-specific size checks.
func uniqueValue(d *json.Decoder, depth int) bool {
	if depth > 128 {
		return false
	}
	token, err := d.Token()
	if err != nil {
		return false
	}
	start, container := token.(json.Delim)
	if !container {
		return true
	}
	var seen map[string]bool
	end := json.Delim(']')
	if start == '{' {
		seen = make(map[string]bool)
		end = '}'
	} else if start != '[' {
		return false
	}
	for d.More() {
		if seen != nil {
			member, err := d.Token()
			key, ok := member.(string)
			if err != nil || !ok || seen[key] {
				return false
			}
			seen[key] = true
		}
		if !uniqueValue(d, depth+1) {
			return false
		}
	}
	token, err = d.Token()
	return err == nil && token == end
}

// encoding/json replaces malformed UTF-8 and unpaired surrogate escapes.
// Reject either before decoding keys, rebuilding commands or relaying receipts.
func validWireJSON(raw []byte) bool {
	if !utf8.Valid(raw) || !json.Valid(raw) {
		return false
	}
	for i := 0; i < len(raw); i++ {
		if raw[i] != '\\' {
			continue
		}
		i++
		if raw[i] != 'u' {
			continue
		}
		unit, _ := strconv.ParseUint(string(raw[i+1:i+5]), 16, 16)
		i += 4
		if unit < 0xd800 || unit > 0xdfff {
			continue
		}
		if unit >= 0xdc00 || i+6 >= len(raw) || string(raw[i+1:i+3]) != "\\u" {
			return false
		}
		low, _ := strconv.ParseUint(string(raw[i+3:i+7]), 16, 16)
		if low < 0xdc00 || low > 0xdfff {
			return false
		}
		i += 6
	}
	return true
}

func boundedBody(r *http.Request) ([]byte, error) {
	max := bodyLimit(r.Method, r.URL.Path)
	if r.Body == nil || r.ContentLength < 1 || r.ContentLength > int64(max) ||
		len(r.TransferEncoding) != 0 || r.Header.Get("Content-Encoding") != "" ||
		len(r.Header.Values("Content-Type")) != 1 {
		return nil, errors.New("invalid request body")
	}
	media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "application/json" {
		return nil, errors.New("invalid request media")
	}
	raw, err := io.ReadAll(io.LimitReader(r.Body, int64(max)+1))
	trimmed := bytes.TrimSpace(raw)
	if err != nil || len(raw) > max || int64(len(raw)) != r.ContentLength ||
		len(trimmed) == 0 || trimmed[0] != '{' || !validWireJSON(raw) {
		return nil, errors.New("invalid request body")
	}
	// Objective lookups already enforce unique keys and scalar values
	// while rebuilding the allowlisted request in objectiveLookup.
	if r.URL.Path != "/v1/intelligence/objectives" && !uniqueValue(json.NewDecoder(bytes.NewReader(raw)), 0) {
		return nil, errors.New("ambiguous request body")
	}
	if len(raw) > 128*1024 && !extendedBody(r.Method, r.URL.Path, raw) {
		return nil, errors.New("invalid request body")
	}
	return raw, nil
}

func (g *gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	isRead := r.Method == http.MethodGet
	if !isRead && (!g.allowWrites || !writeRoute(r.Method, r.URL.Path)) {
		w.Header().Set("Allow", "GET")
		writeJSON(w, http.StatusMethodNotAllowed, `{"error":"METHOD_NOT_ALLOWED"}`)
		return
	}
	if r.URL.IsAbs() || r.URL.Host != "" || r.URL.RawPath != "" || len(r.URL.RawQuery) > 2048 ||
		r.URL.ForceQuery || (isRead && r.ContentLength != 0) || (!isRead && r.URL.RawQuery != "") || len(r.TransferEncoding) != 0 {
		writeJSON(w, http.StatusBadRequest, `{"error":"INVALID_REQUEST"}`)
		return
	}
	path := r.URL.Path
	if ((localModelOperation(path) || path == "/v1/local/status" || path == "/v1/local/chat" || path == "/v1/local/chat-stream" || path == "/v1/local/context-chat" || path == "/v1/local/routes" || path == "/v1/intelligence/routes" || path == "/v1/local/runs" || localEventsRoute.MatchString(path)) && !g.allowLocalAI) ||
		((path == "/v1/intelligence/routes" || path == "/v1/gemini/routes" || path == "/v1/gemini/chats" || geminiEventsRoute.MatchString(path)) && !g.allowGeminiChat) ||
		(geminiConnectionRoute.MatchString(path) && !isRead && r.Method != http.MethodDelete && !g.allowGeminiConnection) {
		writeJSON(w, http.StatusNotFound, `{"error":"NOT_FOUND"}`)
		return
	}
	stream := (isRead && eventRoute(path)) || (!isRead && r.Method == http.MethodPost && path == "/v1/local/chat-stream")
	if (isRead && !readRoute(path)) || (stream && !g.allowStreams) {
		writeJSON(w, http.StatusNotFound, `{"error":"NOT_FOUND"}`)
		return
	}
	query, err := boundedReadQuery(path, r.URL.RawQuery)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, `{"error":"INVALID_REQUEST"}`)
		return
	}
	if path == "/health" {
		writeJSON(w, http.StatusOK, `{"status":"ok"}`)
		return
	}
	ready := path == "/ready"

	var auth string
	if !ready {
		var ok bool
		auth, ok = callerBearer(r)
		if !ok {
			writeJSON(w, http.StatusUnauthorized, `{"error":"UNAUTHORIZED"}`)
			return
		}
	}
	select {
	case g.inFlight <- struct{}{}:
		defer func() { <-g.inFlight }()
	default:
		writeJSON(w, http.StatusServiceUnavailable, `{"error":"CAPACITY_EXHAUSTED"}`)
		return
	}
	if !ready {
		release, ok := g.acquireCaller(auth)
		if !ok {
			writeJSON(w, http.StatusTooManyRequests, `{"error":"CALLER_CAPACITY_EXHAUSTED"}`)
			return
		}
		defer release()
	}
	var raw []byte
	var body io.Reader
	if !isRead {
		raw, err = boundedBody(r)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, `{"error":"INVALID_REQUEST"}`)
			return
		}
		if path == "/v1/intelligence/objectives" {
			raw, err = objectiveLookup(raw)
			if err != nil {
				writeJSON(w, http.StatusForbidden, `{"error":"OBJECTIVE_READ_ONLY"}`)
				return
			}
		}
		// No GetBody or forwarded idempotency headers: do not replay uncertain writes.
		body = io.NopCloser(bytes.NewReader(raw))
	}
	deadline := g.deadline
	if localModelOperation(path) {
		deadline = 25 * time.Second
	}
	if stream {
		deadline = 35 * time.Second
	}
	if path == "/v1/local/chat" {
		deadline = 70 * time.Second
	}
	if path == "/v1/local/chat-stream" {
		deadline = 85 * time.Second
	}
	if path == "/v1/local/context-chat" {
		deadline = 125 * time.Second
	}
	if geminiConnectionRoute.MatchString(path) {
		deadline = 20 * time.Second
	}
	if r.Method == http.MethodPost && (path == "/v1/knowledge" || path == "/v1/local/runs" || path == "/v1/gemini/chats") {
		var semantic struct {
			Operation     string `json:"operation"`
			Method        string `json:"method"`
			UseDocuments  bool   `json:"use_documents"`
			DocumentQuery string `json:"document_query"`
		}
		if json.Unmarshal(raw, &semantic) == nil {
			// Only these existing operations can await bounded private embedding
			// computation. This transport allowance grants no retrieval or inference.
			if path == "/v1/local/runs" && semantic.Operation == "submit" && semantic.UseDocuments {
				deadline = 100 * time.Second
			} else if path == "/v1/knowledge" && semantic.Operation == "search" && (semantic.Method == "vector" || semantic.Method == "hybrid") {
				deadline = 80 * time.Second
			} else if path == "/v1/gemini/chats" && (semantic.Operation == "context_preview" || semantic.Operation == "context_submit") &&
				(semantic.Method == "vector" || semantic.Method == "hybrid") && strings.TrimSpace(semantic.DocumentQuery) != "" {
				deadline = 80 * time.Second
			}
		}
	}
	if r.Method == http.MethodPost && (path == "/v1/local/routes" || path == "/v1/intelligence/routes") {
		var review struct {
			Operation string `json:"operation"`
			GraphNode string `json:"graph_node"`
		}
		if json.Unmarshal(raw, &review) == nil && review.GraphNode != "" &&
			(review.Operation == "preview" || review.Operation == "submit") {
			// Two bounded private-source hashes precede exact graph consent.
			// This changes only the transport budget; Python owns the policy.
			deadline = 50 * time.Second
		}
	}
	ctx, cancel := context.WithTimeout(r.Context(), deadline)
	defer cancel()
	target := *g.origin
	target.Path = path
	target.RawQuery = query
	upstream, err := http.NewRequestWithContext(ctx, r.Method, target.String(), body)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, `{"error":"CORE_UNAVAILABLE"}`)
		return
	}
	if !ready {
		// Forward only the caller bearer. The Python core authenticates and
		// enforces all domain authorization. Never trust forwarded identities.
		upstream.Header.Set("Authorization", auth)
	}
	if !isRead {
		upstream.ContentLength = int64(len(raw))
		upstream.Header.Set("Content-Type", "application/json")
	}
	if stream {
		upstream.Header.Set("Accept", "text/event-stream")
	} else {
		upstream.Header.Set("Accept", "application/json")
	}
	upstream.Header.Set("Accept-Encoding", "identity")
	if id, ok := r.Context().Value(requestIDKey{}).(string); ok {
		upstream.Header.Set("X-Request-ID", id)
	}
	response, err := g.client.Do(upstream)
	if err != nil {
		status := http.StatusBadGateway
		if ready || errors.Is(ctx.Err(), context.DeadlineExceeded) {
			status = http.StatusServiceUnavailable
		}
		if isRead {
			writeJSON(w, status, `{"error":"CORE_UNAVAILABLE"}`)
		} else {
			writeJSON(w, status, `{"error":"MUTATION_OUTCOME_UNKNOWN"}`)
		}
		return
	}
	defer response.Body.Close()
	if ready {
		if response.StatusCode != http.StatusOK {
			writeJSON(w, http.StatusServiceUnavailable, `{"status":"unavailable"}`)
			return
		}
		writeJSON(w, http.StatusOK, `{"status":"ready"}`)
		return
	}
	if response.StatusCode != http.StatusOK && (isRead || response.StatusCode != http.StatusCreated) {
		switch response.StatusCode {
		case 400, 401, 403, 404, 409, 422, 429, 503:
			writeJSON(w, response.StatusCode, `{"error":"CORE_REQUEST_DENIED"}`)
		default:
			writeJSON(w, http.StatusBadGateway, `{"error":"CORE_UNAVAILABLE"}`)
		}
		return
	}
	media, _, err := mime.ParseMediaType(response.Header.Get("Content-Type"))
	encoding := response.Header.Get("Content-Encoding")
	if err != nil || (encoding != "" && encoding != "identity") {
		writeJSON(w, http.StatusBadGateway, `{"error":"INVALID_CORE_RESPONSE"}`)
		return
	}
	if stream {
		if media != "text/event-stream" {
			writeJSON(w, http.StatusBadGateway, `{"error":"INVALID_CORE_RESPONSE"}`)
			return
		}
		flusher, ok := w.(http.Flusher)
		if !ok {
			writeJSON(w, http.StatusBadGateway, `{"error":"STREAM_UNAVAILABLE"}`)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Accel-Buffering", "no")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.WriteHeader(http.StatusOK)
		flusher.Flush()
		buf := make([]byte, 8192)
		remaining := 8 * 1024 * 1024
		for remaining > 0 {
			size := len(buf)
			if remaining < size {
				size = remaining
			}
			n, readErr := response.Body.Read(buf[:size])
			if n > 0 {
				if _, writeErr := w.Write(buf[:n]); writeErr != nil {
					return
				}
				remaining -= n
				flusher.Flush()
			}
			if readErr != nil || ctx.Err() != nil {
				return
			}
		}
		return
	}
	if media != "application/json" || response.ContentLength > maxResponse {
		writeJSON(w, http.StatusBadGateway, `{"error":"INVALID_CORE_RESPONSE"}`)
		return
	}
	result, err := io.ReadAll(io.LimitReader(response.Body, maxResponse+1))
	if err != nil || len(result) > maxResponse || !validWireJSON(result) ||
		!uniqueValue(json.NewDecoder(bytes.NewReader(result)), 0) {
		writeJSON(w, http.StatusBadGateway, `{"error":"INVALID_CORE_RESPONSE"}`)
		return
	}
	writeJSON(w, response.StatusCode, string(result))
}
