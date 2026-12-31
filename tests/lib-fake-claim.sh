# shellcheck shell=bash
# For a fake `docker` to source, first of all: what docker does with the container that stands for a claim
# on a base volume (sandbox-common.sh: `_base_hold()`). It is listed for as long as its input is open,
# so it ends with the process that claimed, however that ends.
#
# $FAKE_CLAIMS is a folder. For each such container that runs it has a file of its name, with the line that
# `docker ps` has for it, and .args has the arguments of the last one. In there .refused makes docker start
# none, with the text in it as the reason, .late has how many lists it takes until they are in one, and .stubborn
# makes a client that does not end by itself, nor by a TERM.

# fake_claim <argument>…: is that container, and ends the fake docker with it; says for a `docker ps` that asks
# for claims which there are, and leaves the rest of the answer to the fake docker. Nothing with other arguments.
fake_claim() {
  if [[ "${1:-}" == ps && "$*" == *ai-containers.base-writing* ]]; then
    local late; late="$(cat "$FAKE_CLAIMS/.late" 2>/dev/null || echo 0)"
    if (( late > 0 )); then echo "$(( late - 1 ))" > "$FAKE_CLAIMS/.late"; else fake_claims; fi
  fi
  [[ "${1:-}" == run && " $* " == *" ai-containers.base-claim="* ]] || return 0
  local a before="" name="" writing="" copying=""
  mkdir -p "$FAKE_CLAIMS"; printf '%s\n' "$*" > "$FAKE_CLAIMS/.args"
  [[ ! -e "$FAKE_CLAIMS/.refused" ]] || { cat "$FAKE_CLAIMS/.refused" >&2; exit 125; }
  for a in "$@"; do
    [[ "$before" != --name ]] || name="$a"
    case "$before $a" in '--label ai-containers.base-writing='*) writing="${a#*=}" ;; '--label ai-containers.base-copying='*) copying="${a#*=}" ;; esac
    before="$a"
  done
  printf '%s\n' "$$" > "$FAKE_CLAIMS/.pid.$name"
  printf '%s|%s|%s|2 seconds ago\n' "$name" "$writing" "$copying" > "$FAKE_CLAIMS/$name"
  cat > /dev/null
  [[ ! -e "$FAKE_CLAIMS/.stubborn" ]] || { trap '' TERM; for (( a = 0; a < 600; a++ )); do sleep 0.1; done; }
  rm -f -- "$FAKE_CLAIMS/$name" "$FAKE_CLAIMS/.pid.$name"
  exit 0
}
# fake_claims: their lines.
fake_claims() { cat "$FAKE_CLAIMS"/ai-containers-claim-* 2>/dev/null || true; }
# fake_claims_end: ends all of them, as a docker does that is started anew, and waits until whoever claimed knows.
fake_claims_end() {
  local f i
  local -a pids=()
  for f in "$FAKE_CLAIMS"/.pid.*; do
    [[ -e "$f" ]] || continue
    pids+=("$(cat "$f")"); rm -f -- "$FAKE_CLAIMS/${f##*/.pid.}" "$f"
  done
  (( ${#pids[@]} > 0 )) || return 0
  kill "${pids[@]}" 2>/dev/null || true
  for (( i = 0; i < 100; i++ )); do kill -0 "${pids[@]}" 2>/dev/null || break; sleep 0.05; done
}
