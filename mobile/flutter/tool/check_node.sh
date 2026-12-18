#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
scratch=$(mktemp -d build/node.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
javac -d "$scratch" android/app/src/main/java/io/github/try2love/code_assistant/NodeSession.java test/NodeSessionTest.java
java -ea -cp "$scratch" io.github.try2love.code_assistant.NodeSessionTest
(cd ../harmony/tsnet && GOWORK=off go test -mod=readonly -count=1 -run '^TestParkedNode$' -v .)
