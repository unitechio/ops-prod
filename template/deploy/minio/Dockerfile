# syntax=docker/dockerfile:1.7
# MinIO bản cộng đồng đã ngừng phát triển (repo archived 04/2026) và không còn image chính thức,
# nên tự build từ mã nguồn. Đây là bản phát hành cuối cùng. Đọc deploy/docs/11-minio.md.
# Không dùng trong CI/CD: save-image.sh build rồi lưu ra file .tar.gz.
FROM --platform=$BUILDPLATFORM golang:1.26-alpine AS build
ARG TARGETOS
ARG TARGETARCH
ARG MINIO_RELEASE=RELEASE.2025-10-15T17-29-55Z
ARG MC_RELEASE=RELEASE.2025-08-13T08-35-41Z
ENV CGO_ENABLED=0 GOTOOLCHAIN=local
RUN apk add --no-cache git
WORKDIR /src
RUN git -c advice.detachedHead=false clone -q --depth 1 --branch "${MINIO_RELEASE}" https://github.com/minio/minio.git \
 && git -c advice.detachedHead=false clone -q --depth 1 --branch "${MC_RELEASE}" https://github.com/minio/mc.git
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build <<'SH'
set -eu
export GOOS="${TARGETOS:-linux}" GOARCH="${TARGETARCH:-amd64}"
build() { # repo, release
  commit="$(git -C "$1" rev-parse HEAD)"
  # RELEASE.2025-10-15T17-29-55Z -> 2025-10-15T17:29:55Z
  version="$(echo "$2" | sed -E 's/^RELEASE\.(.*T[0-9]+)-([0-9]+)-([0-9]+Z)$/\1:\2:\3/')"
  pkg="github.com/minio/$1/cmd"
  (cd "$1" && go build -trimpath -tags kqueue \
    -ldflags "-s -w -X ${pkg}.Version=${version} -X ${pkg}.ReleaseTag=$2 -X ${pkg}.CommitID=${commit} -X ${pkg}.ShortCommitID=$(echo "${commit}" | cut -c1-12)" \
    -o "/out/$1" .)
}
build minio "${MINIO_RELEASE}"
build mc "${MC_RELEASE}"
SH

FROM alpine:3.22
RUN apk add --no-cache ca-certificates tzdata curl
COPY --from=build /out/minio /out/mc /usr/local/bin/
ENV MC_CONFIG_DIR=/tmp/.mc MINIO_UPDATE=off
VOLUME /data
EXPOSE 9000 9001
ENTRYPOINT ["minio"]
CMD ["server", "/data", "--console-address", ":9001"]
