//go:build !grpc_transport

package main

import (
	"errors"
	"os"
)

func configureTransport(g *gateway) (func(), error) {
	if os.Getenv("THINKFRAME_GATEWAY_TRANSPORT") == "grpc" {
		return nil, errors.New("gateway binary lacks gRPC support")
	}
	if v := os.Getenv("THINKFRAME_GATEWAY_TRANSPORT"); v != "" && v != "http" {
		return nil, errors.New("unknown gateway transport")
	}
	return func() {}, nil
}
