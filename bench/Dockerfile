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
# Swift, OCaml and Roc. An archive is unpacked only if it has the checksum given here
# (bench/README.md, "Swift, OCaml and Roc in the image": how to find and check it). With
# none, the image is built without that language, and bench/run.sh says so in its row.
ARG SWIFT_VERSION=6.4.2
ARG SWIFT_SHA256_AMD64=25fb98a4a9c91cf88c81e35098cca1f165ae3ca295d9b776eea9aaa31bed7ed9
ARG SWIFT_SHA256_ARM64=
ARG ROC_VERSION=0.1.0
ARG ROC_SHA256_AMD64=40f3e43f762dbf18597201739a6f645badcd05edbf9ea353805c5453a9336cfd
ARG ROC_SHA256_ARM64=635c38a0128fdc77cfe4f225ecd2e213e24f04fe65e3ccbafea5ca20e041d01f
ARG OCAML_VERSION=5.4.0
ARG DUNE_VERSION=3.25.0
ARG DIGESTIF_VERSION=1.4.2
ARG YOJSON_VERSION=3.0.0
ARG BLOOD_VERSION=0.0.23
ARG BLOOD_SHA256_AMD64=22bc7b4896607dfc0d69dab91db54416b94367b81646e77d12054f682866ec9a
ARG BLOOD_SHA256_ARM64=d91624e00ac7560d213b17b6e0e44bd147710971a15a4fbd6985bf6efb506d7e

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

# checked URL SHA256 DIR: downloads an archive and unpacks it if it has this checksum.
RUN printf '%s\n' '#!/bin/sh' 'set -eu' \
    '[ -n "$2" ] || { echo "no checksum for $1 in bench/Dockerfile" >&2; exit 1; }' \
    'curl -fsSL -o /tmp/archive.tar.gz "$1"' \
    'echo "$2  /tmp/archive.tar.gz" | sha256sum -c -' \
    'mkdir -p "$3"' \
    'tar -xzf /tmp/archive.tar.gz -C "$3"' \
    'rm /tmp/archive.tar.gz' > /usr/local/bin/checked \
 && chmod +x /usr/local/bin/checked

# These three are allowed to fail: a language that can't be installed must not keep the
# others from being measured. (`sh -ec`: each command's failure ends its own step only.)

# Swift (the official build for Debian 12, which runs on 13), with what it links against.
ENV PATH=/opt/swift/usr/bin:$PATH
RUN sh -ec ' \
    case $(dpkg --print-architecture) in \
      amd64) platform=debian12; sum=$SWIFT_SHA256_AMD64 ;; \
      arm64) platform=debian12-aarch64; sum=$SWIFT_SHA256_ARM64 ;; \
    esac; \
    name=swift-$SWIFT_VERSION-RELEASE; \
    checked "https://download.swift.org/swift-$SWIFT_VERSION-release/$platform/$name/$name-$platform.tar.gz" "$sum" /opt/swift-archive; \
    mv "/opt/swift-archive/$name-$platform" /opt/swift; \
    apt-get install -y --no-install-recommends binutils-gold libcurl4-openssl-dev libedit2 libncurses6 libsqlite3-dev \
      libxml2-dev libz3-dev tzdata zlib1g-dev; \
    swift --version' \
 || echo "bench/Dockerfile: Swift is not installed" >&2

# Roc (the release build). The directory with the binary is found, as .github/install-roc.sh does.
ENV PATH=/opt/roc/bin:$PATH
RUN sh -ec ' \
    case $(dpkg --print-architecture) in \
      amd64) platform=linux_x86_64; sum=$ROC_SHA256_AMD64 ;; \
      arm64) platform=linux_arm64; sum=$ROC_SHA256_ARM64 ;; \
    esac; \
    checked "https://github.com/roc-lang/roc/releases/download/$ROC_VERSION/roc-$platform-$ROC_VERSION.tar.gz" "$sum" /opt/roc-archive; \
    bin=$(find /opt/roc-archive -type f -name roc -perm -u+x | head -n 1); \
    mkdir -p /opt/roc; \
    mv "$(dirname "$bin")" /opt/roc/bin; \
    roc version' \
 || echo "bench/Dockerfile: Roc is not installed" >&2

# OCaml through Debian's opam, which checks every package against the checksum in its
# repository; Yojson is the JSON library that the benchmark compares with.
ENV OPAMROOT=/opt/opam OPAMYES=1 OPAMROOTISOK=1
RUN sh -ec ' \
    apt-get install -y --no-install-recommends opam unzip bzip2 rsync; \
    opam init --bare --disable-sandboxing --no-setup; \
    opam switch create haus "ocaml-base-compiler.$OCAML_VERSION"; \
    opam install --switch=haus "dune.$DUNE_VERSION" "digestif.$DIGESTIF_VERSION" "yojson.$YOJSON_VERSION"; \
    opam exec --switch=haus -- ocamlopt -version' \
 || echo "bench/Dockerfile: OCaml is not installed" >&2
ENV OPAM_SWITCH_PREFIX=/opt/opam/haus OCAMLPATH=/opt/opam/haus/lib PATH=/opt/opam/haus/bin:$PATH

# Blood (the release build, SHA-256 checked against the pinned digest above).
ENV PATH=/opt/blood:$PATH
RUN sh -ec ' \
    case $(dpkg --print-architecture) in \
      amd64) platform=linux-x86_64; sum=$BLOOD_SHA256_AMD64 ;; \
      arm64) platform=linux-arm64; sum=$BLOOD_SHA256_ARM64 ;; \
    esac; \
    checked "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/blood-$BLOOD_VERSION-$platform.tar.gz" "$sum" /opt/blood; \
    blood --version' \
 || echo "bench/Dockerfile: Blood is not installed" >&2

# Caches outside the mounted checkout, so a run leaves only results in it (pnpm reads
# its store from npm_config_store_dir and PNPM_STORE_DIR, depending on the version).
ENV npm_config_store_dir=/cache/pnpm PNPM_STORE_DIR=/cache/pnpm GOPATH=/cache/go GOCACHE=/cache/go-build UV_CACHE_DIR=/cache/uv \
    GRADLE_USER_HOME=/cache/gradle ZIG_GLOBAL_CACHE_DIR=/cache/zig
