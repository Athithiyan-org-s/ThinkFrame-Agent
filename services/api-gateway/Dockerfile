# Build the local read gateway; no credentials are passed at build time.
FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod gateway.go query.go main.go ingress.go metrics.go transport_http.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/thinkframe-gateway .
FROM scratch
COPY --from=build /out/thinkframe-gateway /thinkframe-gateway
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/thinkframe-gateway"]
