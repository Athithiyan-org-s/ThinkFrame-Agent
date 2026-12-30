//go:build grpc_transport

package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net/http"
	"os"
	"strings"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	pb "thinkframe/api-gateway/transportv1"
)

func configureTransport(g *gateway) (func(), error) {
	mode := os.Getenv("THINKFRAME_GATEWAY_TRANSPORT")
	if mode == "" || mode == "http" {
		return func() {}, nil
	}
	if mode != "grpc" {
		return nil, errors.New("unknown gateway transport")
	}
	address := os.Getenv("THINKFRAME_GRPC_ADDRESS")
	if !localAddress(address) {
		return nil, errors.New("gRPC address must be fixed loopback")
	}
	cert, err := tls.LoadX509KeyPair(os.Getenv("THINKFRAME_GRPC_CLIENT_CERT"), os.Getenv("THINKFRAME_GRPC_CLIENT_KEY"))
	if err != nil {
		return nil, errors.New("gRPC client identity unavailable")
	}
	ca, err := os.ReadFile(os.Getenv("THINKFRAME_GRPC_CA"))
	roots := x509.NewCertPool()
	if err != nil || !roots.AppendCertsFromPEM(ca) {
		return nil, errors.New("gRPC trust root unavailable")
	}
	conn, err := grpc.NewClient(address,
		grpc.WithTransportCredentials(credentials.NewTLS(&tls.Config{
			MinVersion: tls.VersionTLS12, RootCAs: roots,
			Certificates: []tls.Certificate{cert}, ServerName: "thinkframe-core",
		})), grpc.WithDisableRetry(),
		grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(1<<20), grpc.MaxCallSendMsgSize(2<<20)))
	if err != nil {
		return nil, errors.New("gRPC connection configuration failed")
	}
	g.client.Transport = &grpcTransport{client: pb.NewCoreTransportClient(conn)}
	return func() { _ = conn.Close() }, nil
}

type grpcTransport struct{ client pb.CoreTransportClient }

func (t *grpcTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	var body []byte
	if r.Body != nil {
		defer r.Body.Close()
		var err error
		maximum := bodyLimit(r.Method, r.URL.Path)
		body, err = io.ReadAll(io.LimitReader(r.Body, int64(maximum)+1))
		if err != nil || len(body) > maximum ||
			len(body) > 128<<10 && !extendedBody(r.Method, r.URL.Path, body) {
			return nil, errors.New("invalid gRPC body")
		}
	}
	ctx, cancel := context.WithCancel(r.Context())
	stream, err := t.client.Exchange(ctx, &pb.CoreRequest{
		Method: r.Method, Path: r.URL.Path, Query: r.URL.RawQuery,
		Bearer: r.Header.Get("Authorization"), JsonBody: body,
		EventStream: r.Header.Get("Accept") == "text/event-stream",
		RequestId:   r.Header.Get("X-Request-ID"),
	})
	if err != nil {
		cancel()
		return nil, err
	}
	frame, err := stream.Recv()
	if err != nil || frame.GetHead() == nil {
		cancel()
		return nil, errors.New("missing gRPC response head")
	}
	head := frame.GetHead()
	if head.Status < 200 || head.Status > 599 || strings.ContainsAny(head.ContentType, "\r\n") {
		cancel()
		return nil, errors.New("invalid gRPC response head")
	}
	header := make(http.Header)
	header.Set("Content-Type", head.ContentType)
	return &http.Response{
		StatusCode: int(head.Status), Header: header, ContentLength: -1,
		Body:    &grpcBody{recv: stream.Recv, cancel: cancel},
		Request: r,
	}, nil
}

type grpcBody struct {
	recv    func() (*pb.CoreFrame, error)
	cancel  context.CancelFunc
	pending []byte
}

func (b *grpcBody) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	for len(b.pending) == 0 {
		frame, err := b.recv()
		if err != nil {
			return 0, err
		}
		chunk := frame.GetChunk()
		if frame.GetHead() != nil || len(chunk) == 0 || len(chunk) > 32768 {
			return 0, errors.New("invalid gRPC response chunk")
		}
		b.pending = chunk
	}
	n := copy(p, b.pending)
	b.pending = b.pending[n:]
	return n, nil
}
func (b *grpcBody) Close() error { b.cancel(); return nil }
