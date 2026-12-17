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
# The only shell in the job: the edition line and the summary. Exact bodies, so a comment,
# an mv/rm of enterprise, or an edit of .dockerignore cannot slip in.
check "run steps are exactly: CW_EDITION=ee append + summary (no other shell)" eq \
  '[.jobs[].steps[] | select(has("run")) | .run]' \
  '["echo -en '"'"'\\nENV CW_EDITION=\"ee\"'"'"' >> docker/Dockerfile\n","{\n  echo \"### Image published\"\n  echo\n  echo \"- Tag: \\`${IMAGE}:${TAG}\\`\"\n  echo \"- Digest: \\`${DIGEST}\\`\"\n  echo \"- Pull by digest: \\`${IMAGE}@${DIGEST}\\`\"\n} >> \"$GITHUB_STEP_SUMMARY\"\n"]'
check "run bodies contain no \${{ }} expression (use env)" bash -c '[ "$(yq "[.jobs[].steps[] | select(has(\"run\")) | .run | select(test(\"\\\\$\\\\{\\\\{\"))] | length" "$0")" = 0 ]' "$f"
check "step list is exactly: checkout, edition, buildx, login, build-push, summary" eq \
  '[.jobs[].steps[] | (.uses // "run") | sub("@.*";"")]' \
  '["actions/checkout","run","docker/setup-buildx-action","docker/login-action","docker/build-push-action","run"]'
check "checkout does not persist credentials" eq '.jobs[].steps[0].with' '{"persist-credentials":false}'
check "build step: push true, tag ghcr.io/crmware/chatwoot:<ref_name>, no cache, no extra inputs" eq \
  '[.jobs[].steps[] | select(.id == "build") | .with]' \
  '[{"context":".","file":"docker/Dockerfile","platforms":"linux/amd64","provenance":false,"push":true,"tags":"ghcr.io/crmware/chatwoot:${{ github.ref_name }}"}]'
check "top-level keys are exactly name, on, permissions, jobs" eq 'keys | sort' '["jobs","name","on","permissions"]'
check "one job; its keys are exactly env, runs-on, steps" bash -c '[ "$(yq ".jobs | keys | length" "$0")" = 1 ] && [ "$(yq -o=json -I=0 ".jobs[] | keys | sort" "$0")" = "[\"env\",\"runs-on\",\"steps\"]" ]' "$f"
check "runs-on is exactly ubuntu-latest (no self-hosted)" eq '.jobs[] | ."runs-on"' '"ubuntu-latest"'
check "each step has exactly the expected keys" eq '[.jobs[].steps[] | keys | sort]' \
  '[["name","uses","with"],["name","run"],["name","uses"],["name","uses","with"],["id","name","uses","with"],["env","name","run"]]'
check "login with is exactly registry, username, password" eq '.jobs[].steps[] | select(.uses != null and (.uses | test("docker/login-action"))) | .with' \
  '{"registry":"ghcr.io","username":"${{ github.actor }}","password":"${{ secrets.GITHUB_TOKEN }}"}'
check "summary step env is exactly DIGEST and TAG" eq '.jobs[].steps[-1].env' '{"DIGEST":"${{ steps.build.outputs.digest }}","TAG":"${{ github.ref_name }}"}'
check "image env is ghcr.io/crmware/chatwoot" eq '.jobs[].env' '{"IMAGE":"ghcr.io/crmware/chatwoot"}'
check "builds docker/Dockerfile" eq '[.jobs[].steps[] | .with.file | select(. != null)]' '["docker/Dockerfile"]'
check "publishes to ghcr.io/crmware/chatwoot" grep -q 'ghcr.io/crmware/chatwoot' "$f"
check "logs in to ghcr.io with GITHUB_TOKEN" eq '[.jobs[].steps[] | select(.uses != null and (.uses | test("docker/login-action"))) | .with | [.registry, .password]]' '[["ghcr.io","${{ secrets.GITHUB_TOKEN }}"]]'
check "the set of \${{ }} expressions is exactly the allowlist" bash -c '
  got=$(grep -o "\${{[^}]*}}" "$0" | sed "s/\${{ *//; s/ *}}//" | sort -u | paste -sd, -)
  [ "$got" = "github.actor,github.ref_name,secrets.GITHUB_TOKEN,steps.build.outputs.digest" ]' "$f"
check "the word secrets appears only as secrets.GITHUB_TOKEN" bash -c '! grep -o "secrets[^ ]*" "$0" | grep -qv "^secrets.GITHUB_TOKEN$"' "$f"
check "no secrets: inherit / no vars context" bash -c '! grep -Eq "secrets: *inherit|\\\$\{\{ *vars\." "$0"' "$f"
check "every action pinned by 40-hex SHA with a version comment" bash -c '
  n=$(grep -c "^ *- *uses:\|^ *uses:" "$0"); p=$(grep -Ec "uses: [^ @]+@[0-9a-f]{40} +# v[0-9]+\.[0-9]+\.[0-9]+" "$0"); [ "$n" -gt 0 ] && [ "$n" = "$p" ]' "$f"
check "actions only from actions/ or docker/" bash -c '! grep -E "uses:" "$0" | grep -Evq "uses: (actions|docker)/"' "$f"
check "digest written to the job summary" grep -q 'GITHUB_STEP_SUMMARY' "$f"
check "no pull_request, branch push or workflow_dispatch" bash -c '! grep -Eq "pull_request|workflow_dispatch|branches:" "$0"' "$f"
exit $fail
