#!/usr/bin/env bash
# Runs the real secrets-init service in throwaway compose projects and checks
# which values the services end up with. Needs docker; touches no existing
# project or volume.   ./tests/secrets-init.test.sh
set -uo pipefail
cd "$(dirname "$0")/.."

out="$(mktemp -d)"
# The compose file knows its placeholder by hash. Give it one of our own.
PLACEHOLDER=test-placeholder
HASH="$(printf %s "$PLACEHOLDER" | sha256sum | cut -c1-64)"
sed -E "s/= [0-9a-f]{64} \]/= $HASH ]/" docker-compose.yml > "$out/docker-compose.yml"
grep -q "$HASH" "$out/docker-compose.yml" || { echo "no placeholder hash in docker-compose.yml"; exit 1; }
FAILED=0

dc() { docker compose -f "$out/docker-compose.yml" --project-directory . -p "$PROJECT" --env-file /dev/null "$@"; }
# New project; `existing` = the mongo volume already holds a database.
start() {
  PROJECT="secrets-test-$$-$BASHPID"
  trap 'dc down -v >/dev/null 2>&1; exit "$FAILED"' EXIT
  echo "$2"
  [ "$1" = existing ] && in_volume 'mkdir -p /bitnami/mongodb/data/db && touch /bitnami/mongodb/data/db/WiredTiger'
  return 0
}
in_volume() { dc run --rm --no-deps -T --entrypoint /bin/sh secrets-init -c "$1" 2>/dev/null; }
# boot <JWT_SECRET in .env>
boot() { ENV_JWT="$1"; JWT_SECRET="$1" ENCRYPT_KEY="${ENV_KEY:-}" dc run --rm --no-deps -T secrets-init >/dev/null 2>&1 || check "secrets-init exits cleanly" 0 "$?"; }
show() { JWT_SECRET="$ENV_JWT" ENCRYPT_KEY="${ENV_KEY:-}" dc run --rm --no-deps -T secrets-init show 2>/dev/null; }
# What a service sees: `service` gets .env's JWT_SECRET, `stream` doesn't.
loaded() { in_volume "JWT_SECRET='$1'; ENCRYPT_KEY='${ENV_KEY:-}'; export JWT_SECRET ENCRYPT_KEY; . /gainium-secrets/secrets.env; printf %s \"\${$2:-}\""; }
service_jwt() { loaded "$ENV_JWT" JWT_SECRET; }
stream_jwt() { loaded '' JWT_SECRET; }

check() { # <what> <expected> <actual>
  if [ "$2" = "$3" ]; then echo "  ok    $1"; else echo "  FAIL  $1 (expected '$2', got '$3')"; FAILED=1; fi
}
check_own() { # <what> <value>: 64 hex characters, so generated
  if [[ "$2" =~ ^[0-9a-f]{64}$ ]]; then echo "  ok    $1"; else echo "  FAIL  $1 (got '$2')"; FAILED=1; fi
}

# Each scenario has its own project, so they run side by side.
pids=()
scenario() { "$1" > "$out/$1" 2>&1 & pids+=($!); }

existing_placeholder() {
  start existing "Existing installation, placeholder JWT_SECRET in .env"
  boot "$PLACEHOLDER"; own="$(service_jwt)"
  check_own "services get a JWT_SECRET of their own" "$own"
  check "stream gets the same one" "$own" "$(stream_jwt)"
  check "no ENCRYPT_KEY is handed out" "" "$(loaded "$PLACEHOLDER" ENCRYPT_KEY)"
  check "no ENCRYPT_KEY is stored" "" "$(in_volume 'cat /bitnami/gainium/* | grep ENCRYPT_KEY')"
  check "show reports the values in effect" "ENCRYPT_KEY= JWT_SECRET=$own" "$(show | xargs)"
  boot "$PLACEHOLDER"; check "kept on the next boot" "$own" "$(service_jwt)"
  boot ""; check "kept when .env is cleared" "$own" "$(service_jwt)"
  boot my-own; check "a value set in .env wins" my-own "$(service_jwt)"
  check "stream follows .env" "" "$(stream_jwt)"
  check "show reports the .env value" "JWT_SECRET=my-own" "$(show | tail -1)"
}

existing_custom() {
  start existing "Existing installation, own JWT_SECRET and ENCRYPT_KEY in .env"
  ENV_KEY=my-key; boot my-own
  check "JWT_SECRET unchanged" my-own "$(service_jwt)"
  check "ENCRYPT_KEY unchanged" my-key "$(loaded my-own ENCRYPT_KEY)"
  check "nothing stored" "" "$(in_volume 'ls /bitnami/gainium 2>/dev/null')"
}

existing_placeholder_with_key() {
  start existing "Existing installation, placeholder JWT_SECRET and own ENCRYPT_KEY in .env"
  ENV_KEY=my-key; boot "$PLACEHOLDER"
  check_own "JWT_SECRET generated" "$(service_jwt)"
  check "ENCRYPT_KEY unchanged" my-key "$(loaded "$PLACEHOLDER" ENCRYPT_KEY)"
}

existing_empty() {
  start existing "Existing installation, no JWT_SECRET in .env"
  boot ""; check "nothing generated" "" "$(service_jwt)"
}

new_empty() {
  start new "New installation, empty .env"
  boot ""; own="$(service_jwt)"; key="$(loaded '' ENCRYPT_KEY)"
  check_own "JWT_SECRET generated" "$own"
  check_own "ENCRYPT_KEY generated" "$key"
  boot "$PLACEHOLDER"; check "a placeholder added later counts as not set" "$own" "$(service_jwt)"
  boot ""; check "ENCRYPT_KEY kept" "$key" "$(loaded '' ENCRYPT_KEY)"
}

new_placeholder() {
  start new "New installation, placeholder JWT_SECRET in .env"
  boot "$PLACEHOLDER"; own="$(service_jwt)"
  check_own "JWT_SECRET generated" "$own"
  check "stream gets the same one" "$own" "$(stream_jwt)"
}

stored_placeholder() {
  start existing "Stored JWT_SECRET is a placeholder"
  in_volume "mkdir -p /bitnami/gainium; printf ': \"\${ENCRYPT_KEY:=stored-key}\"; export ENCRYPT_KEY\n: \"\${JWT_SECRET:=$PLACEHOLDER}\"; export JWT_SECRET\n' > /bitnami/gainium/secrets.env"
  before="$(in_volume 'sha256sum /bitnami/gainium/secrets.env')"
  boot "$PLACEHOLDER"; own="$(service_jwt)"
  check_own "JWT_SECRET generated" "$own"
  check "stream gets the same one" "$own" "$(stream_jwt)"
  check "ENCRYPT_KEY unchanged" stored-key "$(loaded "$PLACEHOLDER" ENCRYPT_KEY)"
  check "stored file unchanged" "$before" "$(in_volume 'sha256sum /bitnami/gainium/secrets.env')"
  check "show reports the values in effect" "ENCRYPT_KEY=stored-key JWT_SECRET=$own" "$(show | xargs)"
  boot ""; check "kept when .env is cleared" "$own" "$(service_jwt)"
}

all=(existing_placeholder existing_custom existing_placeholder_with_key existing_empty new_empty new_placeholder stored_placeholder)
for name in "${all[@]}"; do scenario "$name"; done
for pid in "${pids[@]}"; do wait "$pid" || FAILED=1; done
for name in "${all[@]}"; do cat "$out/$name"; done
rm -r "$out"

echo; [ "$FAILED" = 0 ] && echo "all passed" || echo "FAILED"; exit "$FAILED"
