#!/usr/bin/env bash
# Guard for heavy cargo commands on nl-claude01, linked as ~/.local/bin/cargo.
# nl-claude01 is an LXC on nlpve04; a cargo test used up the host's
# memory and the host reset on 15 Dec 2026. Limits (LXC 32 GB) do not help,
# because the host has less free memory than that.
#
# One guarded command at a time, and only with enough memory free on the HOST.
#   CARGO_NEED_GB    free host memory required, whole GB (default 14)
#   CARGO_WAIT_SECS  how long to wait for the lock and the memory (default 600)
set -euo pipefail

REAL="${CARGO_REAL:-$HOME/.cargo/bin/cargo}"
METRICS_URL="${CARGO_MEM_URL:-http://nlpve04:9100/metrics}"
LOCK="${CARGO_LOCK:-$HOME/.cache/cargo-mem-guard.lock}"
NEED="${CARGO_NEED_GB:-14}"
WAIT="${CARGO_WAIT_SECS:-600}"
POLL=10

# First argument that is not a toolchain (+nightly) or a global option.
sub=""; skip=0
for a in "$@"; do
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case "$a" in
    --config|--color|-C|-Z) skip=1 ;;
    +*|-*) ;;
    *) sub="$a"; break ;;
  esac
done

case "$sub" in
  build|b|test|t|check|c|clippy|run|r|bench|doc|d|install|rustc|rustdoc|nextest|fix) ;;
  *) exec "$REAL" "$@" ;;
esac

# cargo called from inside a guarded cargo (build scripts, cargo run) must not
# wait for its own parent.
[ "${CARGO_MEM_GUARD_HELD:-}" = 1 ] && exec "$REAL" "$@"

say() { echo "cargo-mem-guard: $*" >&2; }
[[ "$NEED" =~ ^[0-9]+$ && "$WAIT" =~ ^[0-9]+$ ]] || { say "CARGO_NEED_GB and CARGO_WAIT_SECS must be whole numbers"; exit 2; }

mem_mb() {
  curl -sf --max-time 5 "$METRICS_URL" 2>/dev/null |
    awk '$1=="node_memory_MemAvailable_bytes"{printf "%d", $2/1048576; f=1} END{exit !f}'
}

deadline=$((SECONDS + WAIT))
mkdir -p "$(dirname "$LOCK")"
exec 9>"$LOCK"
if ! flock -n 9; then
  say "another cargo build is running, waiting up to ${WAIT}s"
  flock -w "$WAIT" 9 || { say "REFUSED: the other build is still running after ${WAIT}s"; exit 75; }
fi

told=0
while :; do
  if free=$(mem_mb); then
    [ "$free" -ge $((NEED * 1024)) ] && break
    why="nlpve04 has $((free / 1024)) GB free, ${NEED} GB needed"
  else
    why="cannot read free memory of nlpve04 from $METRICS_URL"
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    say "REFUSED: $why. Set CARGO_NEED_GB lower only if this build is known to need less."
    exit 75
  fi
  [ "$told" = 1 ] || { say "$why, waiting up to ${WAIT}s"; told=1; }
  sleep "$POLL"
done

# Run as a child with fd 9 closed, so a daemon started by the build cannot keep
# the lock. Ctrl-C reaches the child through the process group.
export CARGO_MEM_GUARD_HELD=1
rc=0
"$REAL" "$@" 9>&- || rc=$?
exit "$rc"
