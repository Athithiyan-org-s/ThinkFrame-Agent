FROM rust:1.92-slim AS build
RUN apt-get update && apt-get install -y --no-recommends build-essential libc6-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo build --locked --release
FROM debian:trixie-slim
COPY --from=build /src/target/release/thinkframe-tool-sandbox /usr/local/bin/thinkframe-tool-sandbox
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/thinkframe-tool-sandbox"]
