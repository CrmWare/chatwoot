# CrmWare Chatwoot Installation

This file is CrmWare-owned. It lives under `.claude/` (ignored by upstream's `.gitignore`, force-added here) so the fork never edits upstream files such as `AGENTS.md`. Root `AGENTS.md`/`CLAUDE.md` rules still apply.

- **Mission:** help the team understand, configure, integrate, and evolve our Chatwoot installation while keeping the ability to adopt new `chatwoot/chatwoot` releases.
- **Fork rule:** never edit upstream-tracked files for CrmWare purposes; add new files only (`docs/chatwoot/`, this file). Any unavoidable upstream-file change is a deviation that needs team approval and an entry in `docs/chatwoot/atualizacao.md`.
- **Decision criterion:** follow the 7 steps in the memory index below. Every recommendation cites evidence and a concrete test to run before and after an upgrade.
- **Memory:** update the matching note in the same change whenever version, configuration, or a decision changes.

Memory index (imported):

@../docs/chatwoot/README.md

## i3m evaluation instance (`ssh leiutils-staging`, `/opt/chatwoot`)

- SSH key expires hourly: if `Permission denied (publickey)`, ask the user to run `! ssh-add -t 1h ~/.ssh/leiutils_hetzner`; check with `ssh-add -l`.
- `docker compose exec -T` swallows stdin: run Ruby via `rails runner "…" </dev/null`, or `docker compose cp` a script file in; never heredocs.
- Inside containers use `127.0.0.1` (localhost → `::1`, refused) and add `X-Forwarded-Proto: https` (`FORCE_SSL=true` → 301).
- `.env` changes need `docker compose up -d rails sidekiq` (recreate); `restart` does not reread `env_file`.
- `ACTIVE_RECORD_ENCRYPTION_*` keys are required (Instagram Unified Login, MFA) and must never change once set.
- Frontend swallows API errors (endless spinner): diagnose from `docker compose logs rails` by request id, then `sidekiq` for jobs.
- Instagram: `No Instagram accounts were shared` / `#36103` / missing webhooks are Meta-side (login config assets, app roles in Development mode), not server faults.
- Never echo secrets: generate on the server with `umask 077` and shell builtins; mask `verify_token`/`code`/`state` when printing logs.
