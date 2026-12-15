#!/bin/bash
# Ricompila hardtui (serve Go). I binari sono statici: sulla macchina d'esame
# non serve installare niente.
set -eu
cd "$(dirname "$0")"
# go:embed vuole il motore in questa cartella: copia provvisoria
[ -f hardsnap.sh ] || { trap 'rm -f hardsnap.sh' EXIT; cp ../hardsnap.sh .; }
go vet ./... && go test ./...
for arch in amd64 arm64; do
    CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags '-s -w' -o "bin/hardtui-$arch" ./tui
done
ls -lh bin/
