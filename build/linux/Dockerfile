FROM golang:1.27 AS go-toolchain

FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    git \
    libgtk-3-dev \
    libwebkit2gtk-4.1-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

COPY --from=go-toolchain /usr/local/go /usr/local/go

ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"

RUN go install github.com/wailsapp/wails/v2/cmd/wails@v2.17.4

WORKDIR /src
