#!/bin/bash
# Runs the shell tests in throwaway containers (nothing on this machine is changed).
# Usage: tests/run.sh [name-of-test ...]
set -u
cd "$(dirname "$0")/.." || exit 1
D=docker; docker info >/dev/null 2>&1 || D="sudo docker"
IMG="${SAMNET_TEST_IMAGE:-samnet-wg-test}"
$D build -q -t "$IMG" tests >/dev/null || exit 1
tests=("$@"); [[ $# -eq 0 ]] && for f in tests/shell/*_test.sh; do t="${f##*/}"; tests+=("${t%_test.sh}"); done
out=$(mktemp -d); trap 'rm -rf "${out:?}"' EXIT
pids=()
for t in "${tests[@]}"; do
    $D run --rm --network none --cap-add NET_ADMIN -v "$PWD:/src:ro" "$IMG" timeout 170 bash "/src/tests/shell/${t}_test.sh" >"$out/$t" 2>&1 &
    pids+=($!)
    while (( $(jobs -rp | wc -l) >= ${JOBS:-$(( $(nproc) / 2 + 1 ))} )); do sleep 0.2; done
done
rc=0; for i in "${!pids[@]}"; do wait "${pids[$i]}" || { rc=$?; [[ $rc -ne 124 ]] || echo "${tests[$i]}: stopped after 170 seconds"; }; cat "$out/${tests[$i]}"; done
[[ $rc -eq 0 ]] || exit 1
