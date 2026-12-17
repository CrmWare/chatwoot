#!/usr/bin/env bash
# Shape test for .github/workflows/crmware-i3m-imagem.yml (i3m #62, Task 9 / 4a1 Task 10).
# Needs: yq (mikefarah v4), actionlint. Run from the repo root.
set -u
f=.github/workflows/crmware-i3m-imagem.yml
fail=0
check() { # description, command...
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then echo "PASS $d"; else echo "FAIL $d"; fail=1; fi
}
eq() { [ "$(yq -o=json -I=0 "$1" "$f" 2>/dev/null)" = "$2" ]; }

check "file exists" test -f "$f"
check "actionlint is clean" actionlint "$f"
check "trigger: only push of tags crmware-*" eq '.on' '{"push":{"tags":["crmware-*"]}}'
check "permissions: exactly packages write + contents read" eq '.permissions' '{"packages":"write","contents":"read"}'
check "no job-level permissions override" eq '[.jobs[] | select(has("permissions"))] | length' '0'
check "platform is linux/amd64 only" eq '[.jobs[].steps[] | select(has("with")) | .with.platforms | select(. != null)]' '["linux/amd64"]'
check "CW_EDITION=\"ee\" appended to the Dockerfile" grep -q 'ENV CW_EDITION="ee"' "$f"
check "builds docker/Dockerfile" eq '[.jobs[].steps[] | .with.file | select(. != null)]' '["docker/Dockerfile"]'
check "enterprise is kept (no step removes it)" bash -c '! grep -Eiq "(rm|unlink|git rm)[^#]*enterprise|enterprise[^#]*(rm -|delete)" "$0"' "$f"
check "publishes to ghcr.io/crmware/chatwoot" grep -q 'ghcr.io/crmware/chatwoot' "$f"
check "logs in to ghcr.io with GITHUB_TOKEN" eq '[.jobs[].steps[] | select(.uses != null and (.uses | test("docker/login-action"))) | .with | [.registry, .password]]' '[["ghcr.io","${{ secrets.GITHUB_TOKEN }}"]]'
check "no secret other than GITHUB_TOKEN" bash -c '! grep -o "secrets\.[A-Za-z0-9_]*" "$0" | grep -qv "^secrets.GITHUB_TOKEN$"' "$f"
check "no secrets: inherit / no vars context" bash -c '! grep -Eq "secrets: *inherit|\\\$\{\{ *vars\." "$0"' "$f"
check "every action pinned by 40-hex SHA with a version comment" bash -c '
  n=$(grep -c "^ *- *uses:\|^ *uses:" "$0"); p=$(grep -Ec "uses: [^ @]+@[0-9a-f]{40} +# v[0-9]+\.[0-9]+\.[0-9]+" "$0"); [ "$n" -gt 0 ] && [ "$n" = "$p" ]' "$f"
check "actions only from actions/ or docker/" bash -c '! grep -E "uses:" "$0" | grep -Evq "uses: (actions|docker)/"' "$f"
check "digest written to the job summary" grep -q 'GITHUB_STEP_SUMMARY' "$f"
check "no pull_request, branch push or workflow_dispatch" bash -c '! grep -Eq "pull_request|workflow_dispatch|branches:" "$0"' "$f"
exit $fail
