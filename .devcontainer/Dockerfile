FROM python:3.13-slim-bookworm

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       bash \
       ca-certificates \
       cmake \
       curl \
       file \
       g++ \
       git \
       libayatana-appindicator3-dev \
       libdbus-1-dev \
       libssl-dev \
       librsvg2-dev \
       libwebkit2gtk-4.1-dev \
       libxdo-dev \
       make \
       patchelf \
       pkg-config \
       protobuf-compiler \
       xz-utils \
    && rm -rf /var/lib/apt/lists/*
