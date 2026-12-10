# HCB Code Review Standards

This file is the source of truth for automated and human code review on HCB (`hackclub/hcb` and `hackclub/hcb-private`). Automated reviewers must load this file and `.claude/skills/hcb-review/**` from the protected default branch (`main`), never from the pull request's head branch.

## Verdict Rules (Pass / Fail)

Every review starts with a clear verdict:
- **Passed (`✅ Passed Claude Review`):** Zero verified `P0` or `P1` blocking issues in the PR's changes. Non-blocking `P2`/`P3` notes may be listed without failing the PR.
- **Failed (`❌ Failed Claude Review`):** One or more verified `P0` or `P1` blocking issues exist in the PR's changes.

### Severity Definitions (Impact Tests)
- **P0 (Critical — blocking):**
  - Security vulnerability, authentication/authorization/staff-tier bypass, or cross-organization IDOR.
  - Unauthorized disclosure of private data, PII, credentials, or record existence (across views, search, filters, exports, APIs, broadcasts, or attachment URLs).
  - Money loss, double-payment, wrong debit/credit sign, wrong organization charged, or bypass of financial/approval controls.
  - Irreversible production data corruption/loss, or a zero-downtime deployment outage.
- **P1 (High — blocking):**
  - Deterministic runtime failure or unhandled error on a reachable web, API, webhook, mailbox, or job path (including broken routes, missing helpers, or invalid templates).
  - Backwards-incompatible breaking change to a live public or mobile API contract without versioning or opt-in.
  - Wrong financial, balance, fee, ledger, rollup, or metric calculation, or wrong SQL/pagination semantics.
  - Concurrency/TOCTOU race, non-atomic or non-idempotent side effect around money movement or external APIs, consuming approval/rate budgets before input validation, or sending inaccurate financial/status notifications.
  - Unbounded memory/query work or severe N+1 on tables that grow with organization history, or global UI/CSS regressions breaking core user flows.
  - Unsafe schema migration (table lock/rewrite, dropping a live column, non-concurrent index, unvalidated constraint, or data backfill inside migrations).
- **P2 (Medium — non-blocking):** Secondary edge-case bug, missing test coverage on a non-critical path, minor UX/dark-mode/accessibility issue, or minor inefficiency on a bounded admin view.
- **P3 (Low — omit unless genuinely helpful):** Small cleanup or doc fix. Do not spam style nits.

## What CI Already Owns (Do Not Flag)

Do not spend review budget on checks enforced by `.github/workflows/ci.yml`:
- Code formatting, whitespace, quotes, and lint rules (RuboCop, Prettier, ESLint, ERB Lint, opted-in Herb lint).
- Static Brakeman signatures, `zeitwerk:check`, `annotaterb --frozen`, and basic migration reversibility.
- Untouched pre-existing code outside the PR's scope, unless the PR breaks or interacts unsafely with it.

Note: CI does **not** catch N+1 queries (strict loading logs only; Bullet is development-only), production-only middleware/rate limits, or template validation on views no spec renders.

## Evidence & Falsification Standard

Never guess Ruby, Rails, gem, or codebase behavior. Before reporting any `P0` or `P1`:
1. Read the actual callee, policy, model, route, initializer, or middleware involved.
2. Verify types, units, authorization layers, and error/rescue boundaries from source code.
3. Confirm a real request, job, webhook, or deploy path can hit the issue.

If a claim cannot be verified directly from the code, **drop it or downgrade it**.

## Public Disclosure Safety

On public `hackclub/hcb` PRs, **never** describe an unrelated, unpatched pre-existing security vulnerability (especially entries in `config/brakeman.ignore`) in public review comments — direct those privately to `hcb-security@hackclub.com` without publishing exploit details.

However, **always flag** any security vulnerability or expanded attack surface *introduced by the PR itself* — including wiring a pre-existing unsafe sink, renderer, serializer, or endpoint to a new untrusted, lower-privilege, or unauthenticated entry point. Describe the PR's new exposure and fix direction cleanly without publishing exploit instructions for untouched pre-existing callers.

## Subsystem Checklists

Domain invariants and known false positives live in `.claude/skills/hcb-review/references/` and are routed per changed path by `.claude/skills/hcb-review/SKILL.md`. Keep durable policy here; keep refactable code-level invariants in the references.
