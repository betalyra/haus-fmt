# The benchmark image: the toolchains of the speed benchmarks, pinned, so two
# runs on two machines measure the same compilers and runtimes. No source is
# copied in: bench/run.sh runs in a checkout mounted at /work.
#
#   docker build -t haus-bench - < bench/Dockerfile
#   docker run --rm -v "$PWD:/work" -w /work haus-bench bench/run.sh
#
# The versions are the ones the bindings were last tested with (CI uses Node 26,
# Rust stable, Go 1.27.x; bench/README.md). Change them here, in one place.
FROM debian:trixie-slim

ARG NODE_VERSION=26.13.1
ARG PNPM_VERSION=12.4.1
ARG RUST_VERSION=1.99.0
ARG GO_VERSION=1.27.4
ARG UV_VERSION=0.13.8
ARG ZIG_VERSION=0.17.1
# The JDK's feature release: the newest Temurin build of it (the run records the exact version).
ARG JDK_FEATURE=25
ARG PYTHON_VERSION=3.14

# git: bench fetch reads each corpus's pinned commit from its repository (shallow, blob-less).
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils build-essential pkg-config util-linux procps git

# Node (the official build) and pnpm.
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) node=x64 ;; arm64) node=arm64 ;; *) echo "unsupported: $arch" >&2; exit 1 ;; esac \
 && curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node}.tar.xz" \
    | tar -xJ -C /usr/local --strip-components=1 \
 && npm install -g "pnpm@${PNPM_VERSION}"

# Rust, through rustup, the one toolchain only.
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:$PATH
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain "${RUST_VERSION}"

# Go (the official build).
ENV PATH=/usr/local/go/bin:$PATH
RUN arch=$(dpkg --print-architecture) \
 && curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz" | tar -xz -C /usr/local

# uv (the release build) and CPython, installed into the image (not downloaded at run time).
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) uv=x86_64 ;; arm64) uv=aarch64 ;; *) echo "unsupported: $arch" >&2; exit 1 ;; esac \
 && curl -fsSL "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${uv}-unknown-linux-gnu.tar.gz" \
    | tar -xz -C /usr/local/bin --strip-components=1
ENV UV_PYTHON_INSTALL_DIR=/opt/python UV_PYTHON=${PYTHON_VERSION} UV_PYTHON_PREFERENCE=only-managed
RUN uv python install "${PYTHON_VERSION}"

# A JDK (Eclipse Temurin) for the JVM benchmark, which runs through jvm/'s Gradle wrapper.
ENV JAVA_HOME=/opt/jdk PATH=/opt/jdk/bin:$PATH
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) jdk=x64 ;; arm64) jdk=aarch64 ;; *) echo "unsupported: $arch" >&2; exit 1 ;; esac \
 && mkdir -p /opt/jdk \
 && curl -fsSL "https://api.adoptium.net/v3/binary/latest/${JDK_FEATURE}/ga/linux/${jdk}/jdk/hotspot/normal/eclipse" \
    | tar -xz -C /opt/jdk --strip-components=1

# Zig (the official build).
ENV PATH=/opt/zig:$PATH
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) zig=x86_64 ;; arm64) zig=aarch64 ;; *) echo "unsupported: $arch" >&2; exit 1 ;; esac \
 && mkdir -p /opt/zig \
 && curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-${zig}-linux-${ZIG_VERSION}.tar.xz" \
    | tar -xJ -C /opt/zig --strip-components=1

# Caches outside the mounted checkout, so a run leaves only results in it (pnpm reads
# its store from npm_config_store_dir and PNPM_STORE_DIR, depending on the version).
ENV npm_config_store_dir=/cache/pnpm PNPM_STORE_DIR=/cache/pnpm GOPATH=/cache/go GOCACHE=/cache/go-build UV_CACHE_DIR=/cache/uv \
    GRADLE_USER_HOME=/cache/gradle ZIG_GLOBAL_CACHE_DIR=/cache/zig
