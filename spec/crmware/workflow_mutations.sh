#!/usr/bin/env bash
# Mutation run for workflow_shape_test.sh (i3m #62): applies one edit at a time to
# .github/workflows/crmware-i3m-imagem.yml and requires the shape test to FAIL.
# Exits 1 if any mutation slips through. Restores the workflow on exit. Run from the repo root.
set -u
W=.github/workflows/crmware-i3m-imagem.yml
BASE=$(mktemp); cp "$W" "$BASE"; trap 'cp "$BASE" "$W"; rm -f "$BASE"' EXIT
slipped=0
sub() { # python replace: old new
  OLD=$1 NEW=$2 W=$W python3 -c '
import os
p=os.environ["W"]; s=open(p).read(); o=os.environ["OLD"]
assert o in s, "mutation target not found: "+o
open(p,"w").write(s.replace(o,os.environ["NEW"],1))'
}
mut() { # name, then a command that edits $W
  local n=$1; shift; cp "$BASE" "$W"; "$@"
  if spec/crmware/workflow_shape_test.sh >/dev/null 2>&1; then echo "SLIPPED $n"; slipped=1; else echo "KILLED  $n"; fi
}
EE="echo -en '\\nENV CW_EDITION=\"ee\"' >> docker/Dockerfile"
mut comment_ee        sub "$EE" "# $EE
          true"
mut mv_enterprise     sub "      - name: Set up Docker Buildx" "      - run: mv enterprise /tmp/enterprise
      - name: Set up Docker Buildx"
mut dockerignore      sub "      - name: Set up Docker Buildx" "      - run: echo enterprise >> .dockerignore
      - name: Set up Docker Buildx"
mut secrets_bracket   sub 'secrets.GITHUB_TOKEN' 'secrets["GITHUB_TOKEN"]'
mut tojson_secrets    sub "          TAG: \${{ github.ref_name }}" "          TAG: \${{ github.ref_name }}
          ALL: \${{ toJSON(secrets) }}"
mut secret_other      sub "          TAG: \${{ github.ref_name }}" "          TAG: \${{ github.ref_name }}
          X: \${{ secrets['FOO'] }}"
mut expr_in_run       sub 'echo "- Tag: ' 'echo "${{ github.actor }}"; echo "- Tag: '
mut image_name        sub 'tags: ghcr.io/crmware/chatwoot:' 'tags: ghcr.io/crmware/other:'
mut registry          sub 'registry: ghcr.io' 'registry: docker.io'
mut push_false        sub 'push: true' 'push: false'
mut no_summary        sub 'GITHUB_STEP_SUMMARY' '/dev/null'
mut gha_cache         sub '          push: true' '          push: true
          cache-from: type=gha'
mut persist_true      sub 'persist-credentials: false' 'persist-credentials: true'
mut persist_removed   sub '        with:
          persist-credentials: false
' ''
mut self_hosted       sub 'runs-on: ubuntu-latest' 'runs-on: self-hosted'
mut runs_on_array     sub 'runs-on: ubuntu-latest' 'runs-on: [ubuntu-latest, self-hosted]'
mut job_container     sub '    runs-on: ubuntu-latest' '    runs-on: ubuntu-latest
    container: node:20'
mut job_services      sub '    runs-on: ubuntu-latest' '    runs-on: ubuntu-latest
    services:
      x:
        image: alpine'
mut job_continue      sub '    runs-on: ubuntu-latest' '    runs-on: ubuntu-latest
    continue-on-error: true'
mut job_if            sub '    runs-on: ubuntu-latest' '    runs-on: ubuntu-latest
    if: always()'
mut buildx_with       sub 'docker/setup-buildx-action@8d2750c68a42422c14e847fe6c8ac0403b4cbd6f # v3.12.0' 'docker/setup-buildx-action@8d2750c68a42422c14e847fe6c8ac0403b4cbd6f # v3.12.0
        with:
          driver-opts: network=host'
mut build_env         sub '        id: build' '        id: build
        env:
          FOO: bar'
mut build_continue    sub '        id: build' '        id: build
        continue-on-error: true'
mut login_logout      sub '          password: ${{ secrets.GITHUB_TOKEN }}' '          password: ${{ secrets.GITHUB_TOKEN }}
          logout: false'
mut step_if           sub '      - name: Set up Docker Buildx' '      - if: always()
        name: Set up Docker Buildx'
mut step_timeout      sub '      - name: Login to GHCR' '      - timeout-minutes: 1
        name: Login to GHCR'
mut top_env           sub 'jobs:' 'env:
  FOO: bar

jobs:'
mut top_defaults      sub 'jobs:' 'defaults:
  run:
    shell: bash

jobs:'
exit $slipped
