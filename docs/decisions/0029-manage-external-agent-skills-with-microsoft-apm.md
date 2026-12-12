---
status: accepted
date: 2026-12-09
decision-makers: [tyriis, Jazzlyn]
supersedes: 0005-external-agent-skills-not-committed-to-git (2026-05-12)
---

# Manage external agent skills with microsoft/apm

## Context and Problem Statement

ADR-0005 gitignored `.agents/skills/` and installed external skills with
`npx skills experimental_install`, tracking requirements in `skills-lock.json`.
That flow lives outside the repo's tooling policy: `.mise.toml` pins every other
tool, but nothing provisioned the `npx skills` CLI, so the `AGENTS.md` bootstrap
gate could only run on a machine that already had Node and the CLI. The lock
format is also specific to that tool and carries no policy control over what the
packages may execute.

microsoft/apm (`apm-cli`) is a package manager for agent skills, plugins, and MCP
servers. It keeps a committed manifest (`apm.yml`) plus a committed lockfile
(`apm.lock.yaml`) that pins every dependency to a resolved commit and hashes
every deployed file. It also gates executable primitives: hooks and MCP servers
can be denied per package at project scope.

## Decision Drivers

- Skills and plugins should be reproducible installs from a committed lockfile,
  like the rest of the repo's pinned tooling.
- The bootstrap gate in `AGENTS.md` must work on a fresh clone with no manual
  prerequisites.
- Tool versions belong in `mise`, so `apm` itself needs an aqua entry.
- Executable primitives (hooks, MCP servers) from third-party packages should be
  denied unless the project approves them.

## Considered Options

- Keep the `npx skills` flow and `skills-lock.json` (ADR-0005)
- Adopt microsoft/apm with a committed `apm.yml` + `apm.lock.yaml`
- Commit skill content directly to git (rejected by ADR-0005, unchanged here)

## Decision Outcome

Chosen option: **Adopt microsoft/apm**, superseding ADR-0005.

`apm.yml` declares the dependencies and the deploy targets. `apm.lock.yaml` is
committed and pins resolved commits plus per-file hashes. The target list is
`[agent-skills, hermes]`. `agent-skills` makes the shared `.agents/skills/`
root an explicit, lock-recorded contract instead of an implementation detail of
the hermes target. opencode reads that root through its native compatibility
scan of `.agents/skills/`. opencode is not a target, so apm never writes
opencode-native agents, commands, hooks, or MCP config. See the upstream
targets matrix: <https://microsoft.github.io/apm/reference/targets-matrix/>.
`apm_modules/` and `.agents/skills/` stay gitignored. Self-maintained skills can still opt back in
with a gitignore negation. The `AGENTS.md` gate runs `apm install` when
`.agents/skills/` is absent. The mise policy provisions `apm` through
`.mise.toml` (`aqua:microsoft/apm`), so `mise install` covers the whole
toolchain on a fresh machine. Project scope denies the fluxcd package's hooks
and MCP server via `executables.deny`, and the lock records the denial in
`mcp_omissions`.

### kubesearch drop

The old `skills-lock.json` installed five skills. The apm manifest declares four.
`kubesearch` (source `ionfury/homelab`, path
`.claude/skills/kubesearch/SKILL.md`) is dropped because the upstream path
returns 404. The upstream repo no longer ships it. This is a forced drop, not a
negligent one. The repo's docs cite kubesearch.dev survey data, not the skill
binary, so the recorded survey results in ADRs 0016, 0017, 0018, and 0021 and in
the konflate, otel, forgejo, and searxng specs remain valid as historical data.
For a fresh survey, query kubesearch.dev directly rather than restoring the
skill.

### Consequences

- **Good, because** installs are reproducible from a committed lockfile with
  pinned commits and file hashes.
- **Good, because** the bootstrap gate works on a fresh clone once `mise install` has run, and the repo's mise policy covers `apm`.
- **Good, because** project policy denies executable primitives, and the
  lockfile shows the denials.
- **Bad, because** contributors must run `mise install` (or install `apm` by
  hand) before the gate passes.
- **Bad, because** dependency pins track branch tips, so upstream drift resumes
  at the next upstream push until someone runs `apm update` deliberately.
