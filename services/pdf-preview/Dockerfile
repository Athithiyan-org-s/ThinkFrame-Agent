FROM rust:1.92-slim AS build
COPY main.rs /src/main.rs
RUN rustc --edition=2024 -O /src/main.rs -o /preview
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends poppler-utils tesseract-ocr tesseract-ocr-eng && rm -rf /var/lib/apt/lists/*
COPY --from=build /preview /usr/local/bin/preview
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/preview"]
