FROM golang:1.26-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS deps
WORKDIR /src
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOPROXY=https://proxy.golang.org GOMAXPROCS=3
COPY go.mod go.sum ./
RUN go mod download $(awk '/ v[0-9]/{print ($1=="require"?$2:$1)}' go.mod) && go mod verify
FROM scratch AS locked
COPY --from=deps /src/go.sum /go.sum
FROM deps AS build
COPY *.go ./
RUN --network=none go test -mod=readonly -v -timeout 35s .
RUN --network=none go build -mod=readonly -trimpath -ldflags="-s -w" -o /bridge .
FROM scratch
COPY --from=build /bridge /bridge
USER 65532:65532
ENTRYPOINT ["/bridge"]
