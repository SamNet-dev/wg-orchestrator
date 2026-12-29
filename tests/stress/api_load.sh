#!/bin/bash
# Sends many requests to the API's public health endpoint and counts failures.
# Usage: tests/stress/api_load.sh [number of requests]
#        API_URL=http://127.0.0.1:9000 tests/stress/api_load.sh

URL="${API_URL:-http://127.0.0.1:${API_PORT:-8766}}/health/live"
TOTAL="${1:-1000}"

if ! [[ "$TOTAL" =~ ^[1-9][0-9]*$ ]]; then
    echo "The number of requests must be a positive whole number." >&2
    exit 2
fi

echo "Sending $TOTAL requests to $URL ..."

ok=0
errors=0
start=$(date +%s%N)

for ((i = 0; i < TOTAL; i++)); do
    code=$(curl -s -o /dev/null --max-time 5 -w "%{http_code}" "$URL")
    if [[ "$code" == "200" ]]; then
        ok=$((ok + 1))
    else
        errors=$((errors + 1))
    fi
done

ms=$(( ($(date +%s%N) - start) / 1000000 ))
[[ $ms -lt 1 ]] && ms=1

echo "--------------------------------"
echo "Duration: ${ms} ms"
echo "OK:       $ok"
echo "Errors:   $errors"
echo "RPS:      $((TOTAL * 1000 / ms))"
echo "--------------------------------"

[[ $errors -eq 0 ]]
