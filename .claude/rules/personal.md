## Personal projects

Rules for Ian's non-work projects. The share manifest omits this file, so it never reaches the work repo (`databricks-eng/experimental-ian-marquez`). Put new personal-project rules here, not in the shared rules. Put personal Write/Edit blocks in `hooks/sensitive-paths.personal`.

### Coredump blog (`~/projects/coredump/`)

- Coredump posts and drafts are Ian's own prose. Do not apply the Sentences rules in `communication-style.md` to them. Suggest edits; never rewrite unasked. For tone, use `~/Downloads/ai/me/voice-profile.md`.
- Never auto-invoke `/investigate-support` from `~/projects/coredump/`.
- Save coredump specs, audits and review reports under `~/Downloads/ai/coredump/`.
- PII findings go only in the repo's git-ignored `private/`. Elsewhere, name a finding by post path, line and category, never by value.
- Never put a PII term on a command line, in memory, or in a spec; hooks block the enrolled ones.
- The repo's `AGENTS.md` holds the privacy rules (D73-D88); follow it in every checkout.
