package main

import (
	"crypto/subtle"
	"fmt"
	"net"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

type gatewayMetrics struct {
	next         http.Handler
	mu           sync.Mutex
	count        [6]uint64
	milliseconds [6]uint64
}

type observedWriter struct {
	http.ResponseWriter
	status int
}

func (w *observedWriter) WriteHeader(status int) {
	if w.status != 0 {
		return
	}
	w.status = status
	w.ResponseWriter.WriteHeader(status)
}
func (w *observedWriter) Write(data []byte) (int, error) {
	if w.status == 0 {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(data)
}
func (w *observedWriter) Flush() {
	if w.status == 0 {
		w.WriteHeader(http.StatusOK)
	}
	_ = http.NewResponseController(w.ResponseWriter).Flush()
}
func (w *observedWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

var metricsToken = regexp.MustCompile("^[A-Za-z0-9_-]{32,256}$")

func (m *gatewayMetrics) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/internal/metrics" {
		if os.Getenv("THINKFRAME_METRICS_ENABLED") != "true" {
			http.NotFound(w, r)
			return
		}
		host, _, err := net.SplitHostPort(r.RemoteAddr)
		if err != nil || (host != "127.0.0.1" && host != "::1") ||
			r.Method != http.MethodGet || r.URL.RawQuery != "" {
			http.Error(w, "Forbidden", http.StatusForbidden)
			return
		}
		file, err := os.Open(os.Getenv("THINKFRAME_METRICS_TOKEN_FILE"))
		if err != nil {
			http.Error(w, "Unavailable", http.StatusServiceUnavailable)
			return
		}
		defer file.Close()
		raw := make([]byte, 257)
		n, readErr := file.Read(raw)
		key := strings.TrimSpace(string(raw[:n]))
		if (readErr != nil && n == 0) || n == len(raw) || !metricsToken.MatchString(key) {
			http.Error(w, "Unavailable", http.StatusServiceUnavailable)
			return
		}
		values := r.Header.Values("Authorization")
		if len(values) != 1 || subtle.ConstantTimeCompare([]byte(values[0]), []byte("Bearer "+key)) != 1 {
			http.Error(w, "Unauthorized", http.StatusUnauthorized)
			return
		}
		m.mu.Lock()
		count, elapsed := m.count, m.milliseconds
		m.mu.Unlock()
		w.Header().Set("Content-Type", "text/plain; version=0.0.4")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = fmt.Fprintln(w, "# TYPE thinkframe_gateway_requests_total counter\n# TYPE thinkframe_gateway_request_milliseconds_total counter")
		for code := 1; code <= 5; code++ {
			_, _ = fmt.Fprintf(w, "thinkframe_gateway_requests_total{status=\"%dxx\"} %d\n", code, count[code])
			_, _ = fmt.Fprintf(w, "thinkframe_gateway_request_milliseconds_total{status=\"%dxx\"} %d\n", code, elapsed[code])
		}
		return
	}
	start := time.Now()
	writer := &observedWriter{ResponseWriter: w}
	defer func() {
		code := writer.status / 100
		if code < 1 || code > 5 {
			code = 5
		}
		m.mu.Lock()
		m.count[code]++
		m.milliseconds[code] += uint64(time.Since(start).Milliseconds())
		m.mu.Unlock()
	}()
	m.next.ServeHTTP(writer, r)
}
