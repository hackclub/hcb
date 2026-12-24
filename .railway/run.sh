#!/usr/bin/env bash
# Puma is the only listener. Railway's public Caddy gate authenticates every request.
set -eu
cd /app
export TEST_URL_HOST="${PREVIEW_GATE_HOST:?missing public gate hostname}"
export PREVIEW_BOOT_AT=$EPOCHREALTIME
rm -f tmp/pids/server.pid
echo "[railway] starting preview"

# Keep the heap small enough that filling it doesn't compete with prefetch.
export RUBY_GC_HEAP_0_INIT_SLOTS=1500000 RUBY_GC_HEAP_1_INIT_SLOTS=400000 RUBY_GC_HEAP_2_INIT_SLOTS=100000
exec ruby -r/app/.railway/server.rb bin/rails s -b :: -p "${PORT:-8080}"
