package main

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

type requestIDKey struct{}
type peerBudget struct {
	tokens  float64
	updated time.Time
}
type ingress struct {
	remote    bool
	host      string
	tlsConfig *tls.Config
	mu        sync.Mutex
	peers     map[string]peerBudget
}

// Explicit private device ingress, with no wildcard listener or proxy trust.
func ingressConfiguration(address, cert, key string) (*ingress, error) {
	if (cert == "") != (key == "") {
		return nil, errors.New("incomplete TLS identity")
	}
	i := &ingress{peers: make(map[string]peerBudget), tlsConfig: &tls.Config{MinVersion: tls.VersionTLS12}}
	if localAddress(address) {
		return i, nil
	}
	host, port, err := net.SplitHostPort(address)
	ip := net.ParseIP(host)
	n, pErr := strconv.Atoi(port)
	if err != nil || pErr != nil || n < 1024 || n > 65535 || strconv.Itoa(n) != port ||
		ip == nil || !ip.IsPrivate() || ip.IsLoopback() || ip.IsUnspecified() || cert == "" ||
		os.Getenv("THINKFRAME_GATEWAY_DEVICE_HTTPS_ENABLED") != "true" {
		return nil, errors.New("explicit private HTTPS ingress required")
	}
	name := os.Getenv("THINKFRAME_GATEWAY_DEVICE_HOST")
	if len(name) == 0 || len(name) > 253 || strings.ContainsAny(name, " /\\?#@\t\r\n") {
		return nil, errors.New("invalid device host")
	}
	if net.ParseIP(name) == nil {
		if strings.Contains(name, ":") || strings.HasPrefix(name, ".") || strings.HasSuffix(name, ".") {
			return nil, errors.New("invalid device host")
		}
		for _, label := range strings.Split(name, ".") {
			if len(label) == 0 || len(label) > 63 || strings.HasPrefix(label, "-") || strings.HasSuffix(label, "-") {
				return nil, errors.New("invalid device host")
			}
			for _, c := range label {
				if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
					return nil, errors.New("invalid device host")
				}
			}
		}
	}
	i.remote = true
	i.host = net.JoinHostPort(name, port)
	return i, nil
}

func (i *ingress) admit(host string, now time.Time) bool {
	i.mu.Lock()
	defer i.mu.Unlock()
	b, ok := i.peers[host]
	if !ok {
		if len(i.peers) >= 1024 {
			for peer, entry := range i.peers {
				if now.Sub(entry.updated) > 2*time.Minute {
					delete(i.peers, peer)
				}
			}
		}
		if len(i.peers) >= 1024 {
			return false
		}
		b = peerBudget{tokens: 20, updated: now}
	}
	b.tokens = min(20, b.tokens+max(0, now.Sub(b.updated).Seconds())*5)
	b.updated = now
	if b.tokens < 1 {
		i.peers[host] = b
		return false
	}
	b.tokens--
	i.peers[host] = b
	return true
}

func (i *ingress) wrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var raw [16]byte
		if _, err := rand.Read(raw[:]); err != nil {
			writeJSON(w, http.StatusServiceUnavailable, `{"error":"UNAVAILABLE"}`)
			return
		}
		id := hex.EncodeToString(raw[:])
		w.Header().Set("X-Request-ID", id)
		if i.remote {
			if r.TLS == nil || !strings.EqualFold(r.Host, i.host) {
				writeJSON(w, http.StatusBadRequest, `{"error":"INVALID_REQUEST"}`)
				return
			}
			w.Header().Set("Strict-Transport-Security", "max-age=86400")
			host, _, err := net.SplitHostPort(r.RemoteAddr)
			if err != nil || net.ParseIP(host) == nil || !i.admit(net.ParseIP(host).String(), time.Now()) {
				w.Header().Set("Retry-After", "1")
				writeJSON(w, http.StatusTooManyRequests, `{"error":"RATE_LIMITED"}`)
				return
			}
			if r.URL.Path == "/internal/metrics" {
				writeJSON(w, http.StatusNotFound, `{"error":"NOT_FOUND"}`)
				return
			}
		}
		// Only ingress-generated IDs are forwarded; no client identity headers.
		start := time.Now()
		writer := &observedWriter{ResponseWriter: w}
		defer func() {
			log.Printf("request_id=%s status=%d elapsed_ms=%d", id, writer.status, time.Since(start).Milliseconds())
		}()
		next.ServeHTTP(writer, r.WithContext(context.WithValue(r.Context(), requestIDKey{}, id)))
	})
}
