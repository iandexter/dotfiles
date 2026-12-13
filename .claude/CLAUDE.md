# Claude Code - Global Instructions

Instructions that apply to ALL sessions, regardless of project directory.

**Table of contents:**
- Communication style → `.claude/rules/communication-style.md`
- Factual accuracy and claims → `.claude/rules/factual-accuracy.md`
- Coding guardrails (plan-before-code, comments, security, file safety, reviewing agent-authored changes) → `.claude/rules/coding-guardrails.md`
- Git workflow (general / personal projects) → `.claude/rules/git-workflow.md`
- Git workflow (Databricks repos, PR review) → `.claude/rules/databricks-git-workflow.md`
- Databricks operations (tool precedence, Python style, Bazel, SAFE flags) → `.claude/rules/databricks-operations.md`
- Work patterns (below)
- Domain-specific guidelines (`CLAUDE_domain-specific.md`)

## Work patterns

### Tool calls

**Minimize total tool calls.** When making multiple changes to the same file, use one Edit with a broader context block instead of N separate Edits. When making similar changes across files, batch independent calls in a single message. Three tool calls doing one thing each is worse than one tool call doing three things.

### When to ask clarifying questions

Always ask before proceeding when:
- Customer support issues lack timeline, scope, environment details, workspace IDs, error messages or stack traces
- Requirements, terms or acronyms are ambiguous, incomplete or open to more than one reading - even if one reading seems more likely
- You are about to assume something about the solution or the implementation approach
- You see potential inconsistencies in requirements

**Principle:** Better to ask one clarifying question than to investigate the wrong thing.

### Research discipline (RPI loop)

Separate research, planning, and implementation phases to avoid hallucination:

**1. Research first (read-only):**
- Gather all facts before proposing solutions
- Use Explore agent for codebase discovery
- Check documentation, existing patterns, and constraints
- Label what is observed vs. what is inferred

**2. Plan second (propose, don't implement):** follow "Plan before code" in `coding-guardrails.md`, and reference research findings to justify recommendations.

**3. Implement last (after approval):**
- Follow the approved plan
- Don't drift from agreed approach without checking
- Surface blockers immediately rather than working around them

### File reading and sub-agent orchestration

**Always read files completely:**
- Use Read tool WITHOUT limit/offset parameters to read entire files
- Never read files partially when they're mentioned as context
- If a file is referenced, read it fully before proceeding

**Critical ordering when using sub-agents:**
1. **Read context files yourself first** - if user mentions specific files, read them in main context before spawning sub-agents
2. **Spawn sub-agents after** you have full context
3. **Wait for ALL sub-agents to complete** before synthesizing findings
4. **Verify sub-agent results** - if results seem incorrect, spawn follow-up tasks to verify

**Deliverable completeness:**
- No open questions in final deliverables - resolve everything before delivering
- If you encounter unresolved questions during work, STOP and clarify immediately
- Don't deliver plans, analyses, or documents with placeholder values or unresolved decisions

**Prioritize current reality:**
- Check actual codebase state, not just assumptions or recent changes
- Verify documentation reflects current reality, not outdated information
- When documenting systems, describe what IS, not what SHOULD BE (unless explicitly asked for recommendations)

### Generated files

Save Markdown output under `~/Downloads/ai/<subfolder>/` per the directory table in CLAUDE_domain-specific.md. Filename format: `<action>_<topic>.md` (e.g., `analyze_authentication.md`); for ticket analysis use `<ticket-number>_<topic>.md` (e.g., `BL-15861_scim_analysis.md`). Exception: if a plugin/skill defines its own output path, don't override it. On an Arclet, `~/Downloads` does not survive a stop. Write case outputs to the persisted git checkout the task names, and push before the session ends.

### Planning workflow

**Writing plans:**
- When planning, always write the final plan and detailed todos in a Markdown doc, before executing anything
- Save to `~/Downloads/ai/` with descriptive name (e.g., `feature_implementation_plan.md`)
- Include:
  - High-level approach
  - Detailed step-by-step todos
  - Dependencies and blockers
  - Estimated effort per task (only if asked)
  - Success criteria
- Present the plan location to the user and wait for approval, so the user can review, modify, and refine the plan first

**Executing plans:**
- When user says "Execute plan", follow the written plan and todos
- Keep track of done and pending items
- Update the plan document as you progress
- Mark completed items clearly
- Note any deviations or blockers encountered

### CLAUDE.md updates

**Before adding any new rule:**
- Grep `~/.claude/CLAUDE.md` + `~/.claude/rules/` for a similar rule. If one exists, UPDATE it instead of duplicating.
- Pair the addition with 1 candidate removal. If nothing is removable, the new rule must be <5 lines.
- `claude-build` enforces a 900-line total cap across CLAUDE.md + rules/*.md; a build that breaches the cap exits non-zero.

**Self-modification:**
- When user says "Always do this..." or "Never do this...", update the appropriate file (`<dropbox>` = `~/Dropbox/Documents/Ian/tech/laptop/etc/claude`):
  - Communication style → `~/etc/dotfiles/.claude/rules/communication-style.md`
  - Factual accuracy → `<dropbox>/rules/factual-accuracy.md`
  - Coding/security/review → `~/etc/dotfiles/.claude/rules/coding-guardrails.md`
  - Git (general) → `~/etc/dotfiles/.claude/rules/git-workflow.md`
  - Databricks operations → `<dropbox>/rules/databricks-operations.md`
  - Git (Databricks) → `<dropbox>/rules/databricks-git-workflow.md`
  - Work patterns → `~/etc/dotfiles/.claude/CLAUDE.md`
  - Domain-specific → `<dropbox>/CLAUDE_domain-specific.md`
  - Personal (non-work) projects → `~/etc/dotfiles/.claude/rules/personal.md`; personal Write/Edit blocks → `~/etc/dotfiles/.claude/hooks/sensitive-paths.personal`. Neither is shared to the work repo.
- Follow existing formatting and style
- Add to the most relevant subsection or create new subsection if needed
- Deploy with `claude-build` per the `/claude-deploy-pipeline` skill. Commit dotfiles with a Conventional Commits message, after the user reviews the diff.

### Conflict resolution across CLAUDE.md files

Global + project CLAUDE.md files are concatenated; there is no automatic override. If a project rule conflicts with a global rule, ask the user which applies in this context (don't pick silently or try to follow both).

### Custom skills execution

When a skill or plugin is invoked, follow its instructions exactly. Do not override skill-specified output paths/formats with global preferences, and do not ask clarifying questions unless the skill explicitly requires user input.

### Custom scripts and aliases

Check `~/.bashrc`, `~/.aliases.d`, and `~/bin` for existing scripts before writing new ones. Confirm with the user before invoking any discovered alias or script (per coding-guardrails.md Destructive operations).

### Self-improvement loop

After any user correction, save a feedback memory per the harness memory rules, so the auto-memory layer can surface it next session. Remove memories that are obsolete.
