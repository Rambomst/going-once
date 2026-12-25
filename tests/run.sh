#!/usr/bin/env bash
# Runs the Going Once scenario tests on forever_sim, the headless Forever client from cjber/forever-core.
#
#   tests/run.sh                 # every scenario
#   tests/run.sh "trade good"    # scenarios whose name contains the text
#   GOINGONCE_JOBS=1 tests/run.sh   # one at a time, printing as it goes
#
# Needs luajit, python3 and git. tests/sim.sh fetches the sim at the commit pinned in tests/forever_sim.txt, with
# the Blizzard UI source and client data it runs against, into ~/.cache/goingonce-sim (GOINGONCE_CACHE moves it).
# FOREVER_SIM runs the tests on another forever_sim folder, such as a forever-core checkout's.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sim_env=$("$here/sim.sh")
while IFS='=' read -r name value; do
	export "$name=$value"
done <<<"$sim_env"

cd "$here"
# Each scenario is a client of its own, so they run side by side: GOINGONCE_JOBS processes, one per CPU up to 12.
jobs="${GOINGONCE_JOBS:-$(nproc 2>/dev/null || echo 1)}"
((jobs > 12)) && jobs=12
if ((jobs <= 1)); then
	exec luajit goingonce_test.lua "$@"
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
pids=()
for ((i = 1; i <= jobs; i++)); do
	GOINGONCE_SHARD="$i/$jobs" luajit goingonce_test.lua "$@" >"$out/$i" 2>&1 &
	pids+=($!)
done
status=0
for ((i = 1; i <= jobs; i++)); do
	wait "${pids[i - 1]}" || status=1
	grep -vE '^$|^[0-9]+ passed, [0-9]+ failed$' "$out/$i" || true
done
cat "$out"/* | awk '/^[0-9]+ passed, [0-9]+ failed$/ { p += $1; f += $3 } END { printf "\n%d passed, %d failed\n", p, f }'
exit "$status"
