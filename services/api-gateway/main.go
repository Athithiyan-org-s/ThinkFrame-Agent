package main

import (
	"context"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	address := os.Getenv("THINKFRAME_GATEWAY_LISTEN")
	if address == "" {
		address = "127.0.0.1:8080"
	}
	cert, key := os.Getenv("THINKFRAME_GATEWAY_TLS_CERT"), os.Getenv("THINKFRAME_GATEWAY_TLS_KEY")
	access, err := ingressConfiguration(address, cert, key)
	if err != nil {
		log.Fatal("gateway ingress configuration unavailable")
	}
	g, err := newGateway(os.Getenv("THINKFRAME_GATEWAY_UPSTREAM"), 16, 10*time.Second)
	if err != nil {
		log.Fatal(err)
	}
	closeTransport, err := configureTransport(g)
	if err != nil {
		log.Fatal("gateway transport configuration unavailable")
	}
	defer closeTransport()
	g.allowWrites = os.Getenv("THINKFRAME_GATEWAY_WRITES_ENABLED") == "true"
	g.allowStreams = os.Getenv("THINKFRAME_GATEWAY_STREAMS_ENABLED") == "true"
	g.allowLocalAI = os.Getenv("THINKFRAME_GATEWAY_LOCAL_AI_ENABLED") == "true"
	g.allowGeminiChat = os.Getenv("THINKFRAME_GATEWAY_GEMINI_CHAT_ENABLED") == "true"
	g.allowGeminiConnection = os.Getenv("THINKFRAME_GATEWAY_GEMINI_CONNECTION_ENABLED") == "true"
	listener, err := net.Listen("tcp", address)
	if err != nil {
		log.Fatal("gateway listener unavailable")
	}
	server := &http.Server{
		Handler: access.wrap(&gatewayMetrics{next: g}), ReadHeaderTimeout: 3 * time.Second,
		ReadTimeout: 5 * time.Second, WriteTimeout: 135 * time.Second,
		TLSConfig:   access.tlsConfig,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 * 1024,
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if server.Shutdown(shutdown) != nil {
			_ = server.Close()
		}
	}()
	log.Print("bounded gateway started")
	serve := func() error {
		if cert != "" {
			return server.ServeTLS(listener, cert, key)
		}
		return server.Serve(listener)
	}
	if err := serve(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Print("gateway server stopped unexpectedly")
		stop()
		<-finished
		os.Exit(1)
	}
	stop()
	<-finished
}
