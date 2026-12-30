FROM rust:1.92-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends build-essential libc6-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN --mount=type=secret,id=build_ca,target=/etc/ssl/certs/ca-certificates.crt \
    cargo build --locked --release
FROM debian:trixie-slim
COPY --from=build /src/target/release/thinkframe-tool-sandbox /usr/local/bin/thinkframe-tool-sandbox
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/thinkframe-tool-sandbox"]
