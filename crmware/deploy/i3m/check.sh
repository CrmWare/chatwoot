#!/usr/bin/env bash
# Static checks for the i3m evaluation stack. Run from anywhere; exits non-zero on the first failure.
set -euo pipefail

cd "$(dirname "$0")"

CHATWOOT_IMAGE='chatwoot/chatwoot:v4.20.1@sha256:49cf2b0dbbe5610417769bee15ae8a7d0474eab331ea8dbd9f3aae06d07b42cb'
CADDY_IMAGE='caddy:2-alpine@sha256:5f5c8640aae01df9654968d946d8f1a56c497f1dd5c5cda4cf95ab7c14d58648'
POSTGRES_IMAGE='pgvector/pgvector:pg16@sha256:484e838076e04939d27d3e176e91c86eea96236126023be8d3059761122e579f'
REDIS_IMAGE='redis:7-alpine@sha256:7f7d30b7fdd09467bac58198a1f166dd69789d348d4fe859cccb20e0cf287fbe'

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

pass() {
  echo "ok: $1"
}

for required in docker-compose.yml .env.example Caddyfile; do
  [ -f "$required" ] || fail "missing $required"
done

# .env and redis.conf hold secrets and only exist on the server; compose needs both paths to resolve.
created_files=()
if [ ! -e redis.conf ]; then
  : > redis.conf
  created_files+=(redis.conf)
fi
if [ ! -e .env ]; then
  cp .env.example .env
  created_files+=(.env)
fi
cleanup() {
  if [ "${#created_files[@]}" -gt 0 ]; then
    rm -f "${created_files[@]}"
  fi
}
trap cleanup EXIT

compose() {
  docker compose --env-file .env.example -f docker-compose.yml "$@"
}

compose config -q || fail "docker compose config is invalid"
pass "compose config valid"

config_json="$(compose config --format json)"

published="$(jq -c '[.services | to_entries[] | select(.value.ports != null) | .key]' <<<"$config_json")"
[ "$published" = '["caddy"]' ] || fail "only caddy may publish ports, got $published"
caddy_ports="$(jq -c '[.services.caddy.ports[] | "\(.published):\(.target)"] | sort' <<<"$config_json")"
[ "$caddy_ports" = '["443:443","80:80"]' ] || fail "caddy must publish exactly 80 and 443, got $caddy_ports"
pass "only caddy publishes 80/443"

expected_images="$(jq -cn --arg c "$CADDY_IMAGE" --arg r "$CHATWOOT_IMAGE" --arg p "$POSTGRES_IMAGE" --arg d "$REDIS_IMAGE" \
  '{caddy: $c, rails: $r, sidekiq: $r, postgres: $p, redis: $d}')"
actual_images="$(jq -c '.services | map_values(.image)' <<<"$config_json")"
[ "$(jq -cS . <<<"$actual_images")" = "$(jq -cS . <<<"$expected_images")" ] || fail "images differ from pinned digests: $actual_images"
pass "images pinned by digest"

bad_networks="$(jq -c '[.networks // {} | to_entries[] | select(.key == "leiutils" or (.value.name // "" | test("leiutils")) or .value.external == true) | .key]' <<<"$config_json")"
[ "$bad_networks" = '[]' ] || fail "external or leiutils networks present: $bad_networks"
pass "no external or leiutils networks"

bad_restart="$(jq -c '[.services | to_entries[] | select(.value.restart != "unless-stopped") | .key]' <<<"$config_json")"
[ "$bad_restart" = '[]' ] || fail "services without restart: unless-stopped: $bad_restart"
bad_logging="$(jq -c '[.services | to_entries[] | select(.value.logging.options["max-size"] != "10m" or .value.logging.options["max-file"] != "3") | .key]' <<<"$config_json")"
[ "$bad_logging" = '[]' ] || fail "services without log limits 10m x 3: $bad_logging"
pass "restart policy and log limits"

unsafe="$(jq -c '[.services | to_entries[] | select(.value.privileged == true or .value.network_mode == "host" or ([.value.volumes[]?.source // ""] | any(test("docker.sock")))) | .key]' <<<"$config_json")"
[ "$unsafe" = '[]' ] || fail "privileged, host network or docker.sock in: $unsafe"
pass "no privileged, host network or docker.sock"

secret_args="$(jq -c '[.services | to_entries[] | select(([.value.command, .value.entrypoint] | tostring) | test("requirepass|PASSWORD")) | .key]' <<<"$config_json")"
[ "$secret_args" = '[]' ] || fail "secrets in command/entrypoint of: $secret_args"
pass "no secrets in process arguments"

docker run --rm -v "$PWD/Caddyfile:/etc/caddy/Caddyfile:ro" "$CADDY_IMAGE" \
  caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || fail "Caddyfile does not validate"
pass "Caddyfile valid"

for secret in SECRET_KEY_BASE REDIS_PASSWORD POSTGRES_PASSWORD ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT; do
  grep -qE "^${secret}=$" .env.example || fail ".env.example must declare $secret with an empty value"
done
grep -qx 'FORCE_SSL=true' .env.example || fail ".env.example must set FORCE_SSL=true"
pass ".env.example has empty secrets and FORCE_SSL=true"

echo "ALL CHECKS PASSED"
