#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p ../../../../.tmp
scratch=$(mktemp -d ../../../../.tmp/strategies.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
javac -d "$scratch" StrategyProbe.java StrategyTest.java ../../android/app/src/main/java/io/github/try2love/code_assistant/ReadingJournal.java
java -Djava.io.tmpdir="$scratch" -cp "$scratch" io.github.try2love.code_assistant.StrategyTest
python3 -B test_results.py
