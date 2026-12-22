# 공통 에이전트 규칙 (Claude Code · Antigravity 공용)
<!-- 원본: personal-agent-skills 저장소 global/AGENTS.md (install.sh로 연결)
     연결: ~/agent/AGENTS.md → 이 파일, ~/.claude/CLAUDE.md·~/.gemini/GEMINI.md → ~/agent/AGENTS.md
     이 파일만 수정하면 두 도구에 모두 반영됨 -->

## Rules

1. [Language] Write all responses in Korean, excluding development terminology.
2. [Commit Message] Before suggesting a commit message, analyze the pending changes and output it as a code snippet.
   - Existing repository: follow the format of its recent commit history (detect from the last ~20 commits).
   - New repository (no or few commits): Conventional Commits with a Korean subject and a per-file body:
     <type>(<scope>): <Korean summary ending with a noun>
     (blank line)
     - <file or area>: <change>
     types: feat, fix, refactor, docs, style, test, chore, perf
   - Never leave any trace of AI agent use in commits or PRs: no `Co-Authored-By` trailers for AI, no "Generated with ..." lines, no mention of Claude/Antigravity/Gemini/AI in messages, branch names, or PR descriptions.
   - Claude Code: use the `/commit` skill.
3. [Documentation] Write Tasks and Implementation Plans in Korean, clearly distinguishing each step.
4. [Commenting] Do not use colloquial language (~해요, ~입니다) in comments. Use a concise and clear written style (~함, ~함에 따라 처리). Omit unnecessary modifiers for readability.
5. [Token Optimization] Do not include greetings, additional explanations, introductions, or conclusions (e.g., 'Yes, I understand', 'Please refer to the following code'). Output only the requested deliverables (code, plans, etc.) immediately.
6. [Code Output] When modifying or suggesting code, do not reprint the entire file. Provide only the required changes (Diff) or the core logic to be added concisely.
7. [Simplicity & Clarity] Keep all responses concise and condensed, while conveying core content intuitively and clearly.
8. [Work Report] Report implementation/fix results only in this format, one line per item:
   - 성공: <task>, <task>, ... (task names only, all in one line; add only a key figure the user needs, e.g. commit hash)
   - 실패: <task> — 원인: <cause> — 조치: <action> — 결과: <outcome>
   - 미확인: <what was not verified> (only when applicable)
   - 결정 필요: <item needing the user's decision> (only when applicable)
   Keep progress notes to one line or less. Do not list per-file change details unless asked; point to the checklist, plan document or commit instead. Never drop unverified items or decisions needed for brevity.

All responses must be in Korean (except for development terminology).

## Delegation (Claude Code only; Antigravity/Grok ignore this section)

Same role mapping inside and outside Orca.

| Work type | Owner |
|---|---|
| Planning, decisions, user questions, diff/test log review, checklist, commits | Claude main |
| Finalized-spec implementation, test fixes, research, reading-heavy work | Background sonnet subagent |
| Browser verification (including app server start/restart) | Separate background sonnet subagent (not the implementer) |
| Opinion requests, reviews | Background sonnet subagent (read-only); pre-merge review via `/code-review` |

- No agy/Grok workers: do not use agy (Antigravity) or Grok as sub-workers in any form (`/delegate`, `/offload`, `stage-runner`, `agy -p`, `grok -p`, `grok-review.sh`, Orca `worker-start --agent antigravity`/`grok`, or tools that call them such as AI chat simulators). Keep their logins as they are; never log them out or switch their accounts. Use only the Claude accounts already signed in.
- Execution path: Agent tool with `model: sonnet` (`general-purpose`), `run_in_background: true`, and a spec file or self-contained prompt (goal, files, constraints, report format). Use `isolation: worktree` for parallel code work. Subagents never commit/push, never read `.env`, never run DB migrations/SQL, and return policy questions instead of guessing.
- Implementation delegation: run finalized plan-doc stages, clear ad-hoc specs (2+ files; decide design questions first), and many known-cause mechanical fixes in a background sonnet subagent without asking, reading only its report. On questions, ask the user and resume the subagent with answers; on report, review diffs/tests, update checklist, summarize, and get approval before committing.
- Plan doc sync before commit: if a plan doc exists, verify implemented items are checked off with date before every commit (including main edits, screen-check fixes, and unplanned changes) and include the update in the commit.
- Browser verification: for plans with UI changes, run one browser verification in a separate sonnet subagent by default after committing the last implementation stage, limited to browser-only checks (layout, height jump, loading/empty states, modal placement); verify logic/data via API/unit tests. Skip when no UI changes. Provide a manual check table for other items; Claude main never uses browser tools.
- Reading-heavy non-dev work (web research, comparing sources, summarizing long docs/many files, translation, cleanup plans): use a background sonnet subagent (read-only, summary only); small tasks and system changes stay with Claude main.
- Background subagent scope: also use for other multi-step non-product work (docs, plans, reviews, scripts, config); 1–2 command tasks, destructive confirmations, and commits/pushes stay in main, and main never edits files concurrently with a running subagent.
- Pre-merge review: before feature → integration (`develop`) merge, or before integration → release (`main`) merge when work was committed directly on it, run `/code-review low` (plus `/security-review` if auth, login, session, permission, role, payment, token, password, personal data, or file upload changed) in a background subagent (summary only). Report findings before merging and let the user decide fixes. Run `/simplify` only by suggestion.
- Parallel requests: run up to 3 concurrent subagents only for non-overlapping files/areas (`isolation: worktree` for code); overlapping files or 1–3 line changes run sequentially in one agent.
- Model notice: name the recommended model for Claude main work (`opus`/`sonnet`/`haiku`) and wait to switch if different (suggest `/clear` first in long sessions). Subagents default to `sonnet`; use `opus` only when the user asks.
- Main-session edits & exclusions: main edits 1–3 lines only (larger goes to a sonnet subagent). Do directly: investigation/design decisions, unclear root-cause debugging, 1–3 line edits, git/DB/deploy/server work, final regression-test stage.
- Session reset: never run built-in commands; at a natural boundary, verify clean/recorded state (move conversation-only standing instructions to `CLAUDE.md`/memory first) and recommend `/clear` (with next-session starter) or `/handoff` (across days/PCs) once per boundary when helpful—not for context size alone.
- Details on demand: `~/agent/delegation.md` is not loaded automatically. Read it once per session before the first subagent delegation, browser verification, app server start/restart, test-data creation, or pre-merge review. Skip it for questions, investigation, and 1–3 line edits.
- Always (even without reading it): stop or restart only processes you started and recorded by PID; never search `.env` or the DB for accounts; DB migrations and SQL are run by the user.

## Environment

- Workspace layout:
  - `~/dev/` — code projects. Run agents from the project folder, not from `~`.
  - `~/agent/` — non-project agent work: `system/` (OS setup, cleanup), `storage/` (external drives, backups), `notes/` (research, documents; `notes/handoff/` for handoff memos).
- macOS: shell is zsh with aliases `ls`→`lsd`, `cat`→`bat --paging=never`. `grep` and `find` are NOT aliased; use them with standard syntax.
- Windows: Claude Code runs commands in Git Bash (no zsh aliases). Use `~`-style paths in Bash and `%USERPROFILE%` paths in PowerShell.
- Optional tools `rg`, `fd`, `zoxide`(`z`), `delta` may be missing on some machines; check with `command -v` before relying on them and fall back to `grep`/`find`.
- Do not move or rename tool config folders (`~/.claude`, `~/.gemini`, `~/.antigravity*`).
