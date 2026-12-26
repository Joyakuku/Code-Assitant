#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
scratch=$(mktemp -d build/node.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
javac -d "$scratch" android/app/src/main/java/io/github/try2love/code_assistant/{NodeSession,SyncHandoff}.java test/NodeSessionTest.java \
    android/app/src/main/java/io/github/try2love/code_assistant/BrowserUrl.java test/BrowserUrlTest.java \
    android/app/src/main/java/io/github/try2love/code_assistant/ReadingJournal.java test/ReadingJournalTest.java \
    android/app/src/test/java/io/github/try2love/code_assistant/SyncHandoffTest.java
java -ea -Djava.io.tmpdir="$scratch" -cp "$scratch" io.github.try2love.code_assistant.ReadingJournalTest
java -ea -cp "$scratch" io.github.try2love.code_assistant.NodeSessionTest
java -ea -cp "$scratch" io.github.try2love.code_assistant.BrowserUrlTest
java -ea -cp "$scratch" io.github.try2love.code_assistant.SyncHandoffTest
(cd ../harmony/tsnet && GOWORK=off go test -mod=readonly -count=1 -run '^TestParkedNode$' -v .)
