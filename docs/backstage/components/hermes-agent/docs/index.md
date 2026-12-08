# hermes-agent

Hermes Agent gateway + community WebUI frontend. Two containers in one pod, sharing the PVC mounted at `/opt/data`.

## architecture

- `hermes` container: Hermes gateway, `api_server` on `:8642`, runs as uid `10000`, `HERMES_HOME=/opt/data`.
- `webui` container: `ghcr.io/nesquena/hermes-webui` on `:8787`, runs as uid `10000` (non-root,
  `allowPrivilegeEscalation: false`, all capabilities dropped, `readOnlyRootFilesystem: true`),
  `HOME=/opt/data`, `HERMES_HOME=/opt/data`.
- Both containers deliberately share **one uid and one agent home** — do not split either (see below).
- WebUI chat is gateway-backed: `HERMES_WEBUI_CHAT_BACKEND=gateway` -> `http://localhost:8642`. Auth reuses the shared secret's `API_SERVER_KEY` via `envFrom` fallback (no `HERMES_WEBUI_GATEWAY_API_KEY` set — do not add one).
- `HERMES_WEBUI_GATEWAY_USE_RUNS_API=true` opts the WebUI into the Runs API transport — required for tool-approval cards in the WebUI.

## critical: HERMES_HOME on BOTH containers — and we share the home on purpose

Both containers MUST set `HERMES_HOME: /opt/data`, and that home is **intentionally shared**. The WebUI reads
the gateway's `state.db` / `sessions/` from it, and that is precisely what makes gateway activity — for example
**Discord sessions** — appear in the WebUI session list. Splitting it (per-container `HERMES_HOME`, a separate
`HOME`, or its own volume) silently removes that visibility. It is a feature, not a leak: do not "clean it up".

The same reasoning fixes the uid: one home written by two containers needs one consistent owner, which is why
`webui` runs as uid `10000` like the gateway. Running the WebUI as root (as it did until PR #10524) produced the
mirror-image failure — root-owned files in the shared PVC that the gateway could not modify.

### legacy shadow profile at `/opt/data/.hermes/`

Before `fd5f09e3e` set `HERMES_HOME` on the webui, it fell back to `$HOME/.hermes` and built a **shadow profile**
at `/opt/data/.hermes/` with its own `auth.json`, `config.yaml` and `state.db`. The model picker then read the
shadow `auth.json` while `hermes auth …` run on the gateway side edited `/opt/data/auth.json`, so removals and
cleanup never took effect. Symptom: a removed provider keeps showing in the WebUI model picker.

That directory still exists on volumes created before the fix, but it is now **orphaned residue** — nothing
writes to it once you set `HERMES_HOME`, its `.env` is 0 bytes, it needs no migration, and you can remove it safely
(~13 MB). It is **not** the cause of a stale model picker on current versions. Use the cache procedure below.

If `HERMES_HOME` is ever missing again, the shadow profile comes back and this is how to spot it:

```shell
grep -o 'opencode[a-z-]*' /opt/data/.hermes/auth.json
```

Entries there while `HERMES_HOME` is unset mean the shadow profile is live.

## model picker shows a stale/removed provider

Wipe in order (shell into the relevant container):

1. Remove the credential pool entry on the gateway side: `hermes auth list` then `hermes auth remove <provider> <index>` (index required, from the list). This also suppresses env-var re-seeding for that provider.
2. Frontend cache: `rm /opt/data/webui/models_cache.json` (webui container).
3. Gateway model-discovery cache: `rm /opt/data/provider_models_cache.json`.
4. Bounce the pod — a running process may hold a stale cache in memory and rewrite removed files: `kubectl rollout restart deployment/hermes-agent-tyriis -n hermes-agent`
5. Hard-reload the picker page. Caches rebuild lazily on next picker request.

Caches are safe to remove: they regenerate. If a removed cache reappears with old content, an uncleaned source is
still feeding it — with `HERMES_HOME` set (as it should be) that is no longer the shadow `auth.json`, so check the
credential pool and the provider's own cache.

## ownership: one uid for the shared PVC

Both containers run as uid/gid `10000`, and the pod sets `fsGroup: 10000` with
`fsGroupChangePolicy: OnRootMismatch`, so every file written to `/opt/data` gets one consistent owner and either
container can read or modify it.

Volumes created while the WebUI still ran as root contain root-owned leftovers. The `init-fix-ownership`
initContainer runs on every start and chowns **only root-owned entries** under `/opt/data` (top two levels,
`lost+found` excluded) — it never recursively chowns the whole PVC, so gateway data that is already fixed is
never traversed, and it is a no-op once the tree is clean.

Manual file surgery under `/opt/data` can now be done from either container.

## agent image upgrades

The WebUI's virtualenv (`/opt/data/webui-venv`) is rebuilt whenever the agent source or the WebUI requirements
modify: `init-agent-src` stamps the agent image's build time (`stat -c %Y /opt/hermes`) into
`/tmp/agent-src/.source-rev`, and the WebUI compares that plus the mtime of `/apptoo/requirements.txt` against
`$VENV/.build-rev`. The image build stamps both files and does not copy them at runtime, so they stay stable
fingerprints. We use `requirements.txt` rather than `README.md` or `uv.lock` on purpose: it modifies only when the
venv actually needs rebuilding, so unrelated image rebuilds don't trigger a needless multi-minute reinstall.
Previously the build created the venv only when the directory was missing, so a `ghcr.io/tyriis/hermes-agent` bump never
reached the WebUI's Python environment.

Trade-off: a rebuild removes and recreates the venv, so a failed `uv pip install` (registry or network trouble)
CrashLoops the WebUI instead of booting with a stale-but-working venv. That matches first-boot behaviour, and the
we pin image tags by digest, so it should be rare.

The staged agent source must be **writable by uid 10000**: `setuptools` writes `hermes_agent.egg-info` into the
source tree while building the wheel, so `init-agent-src` ends with `chown -R 10000:10000 /tmp/agent-src`. Without
that the build dies with `error: Cannot update time stamp of directory 'hermes_agent.egg-info'` and the WebUI
CrashLoops. Upstream hits the same trap and stages into a writable `/app` for the same reason.

The WebUI `startup` probe is deliberately generous (`periodSeconds: 10`, `failureThreshold: 60`, ~10 min). Because
the rebuild runs in the foreground before the server starts, and removes the venv first, a probe timeout would kill
the build halfway and loop on it rather than recovering.

The WebUI memory limit is `320Mi`, raised from `256Mi` after the OOM killer stopped the rebuild at 256 Mi (exit 137, ~53 s
in). A completed rebuild fits within 256 Mi, so this is headroom for the install spike rather
than a new steady-state requirement — if OOMKills recur, raise it further rather than suspecting the rebuild.

## editing this manifest: keep shell variables unbraced

The `hermes-agent` HelmRelease contains shell scripts (`init-agent-src`, the `webui` args), and it is also subject
to Flux `postBuild` variable substitution. **Write shell variables unbraced — `$VAR`, never `${VAR}`.** The
substitution pass rewrites the braced form before the shell ever sees it, so `${VAR}` is either blanked (silent
corruption) or, with strict substitutions enabled — the default since kustomize-controller v1.9 — fails the entire
HelmRelease:

```text
post build failed for 'HelmRelease...': envsubst error: variable substitution failed: variable not set (strict mode): "REV"
```

Only the braced form triggers this: `$VAR`, `$(command)`, `$1` and `$@` stay untouched. The only `${...}` that
should appear in this file are the real placeholders (`${APP}`, `${AGENT_NAME}`). Note that `$$` collapses to `$`,
so a shell PID must be written `$$$$` if it is ever needed.

Check any edit before merging — this reproduces the cluster's build locally:

```shell
flux build kustomization hermes-agent-tyriis \
  --path kubernetes/main/apps/hermes-agent/app \
  --kustomization-file kubernetes/main/apps/hermes-agent/flux-sync.yaml \
  --strict-substitute --dry-run
```

You must pass `--strict-substitute`: without it the CLI substitutes empty strings and the corruption stays invisible.

## approvals

- The gateway classifies `api_server` sessions (and thus gateway-backed WebUI chat on current agent versions) as
  **unattended**: no interactive prompt. `approvals.unattended_mode` decides — `deny` (default) blocks flagged
  commands instantly, `approve` auto-allows. Do not flip to `approve` without a deliberate trust decision.
- Approval cards in the WebUI ride the Runs API (see env var above) and additionally require agent-side support (upstream `NousResearch/hermes-agent` approvals PR). On agent <= v2026.9.14 the gate denies before emitting a pending request.
- Interactive approve/deny round-trips currently work on messaging surfaces (Discord) and CLI.
