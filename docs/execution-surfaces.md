# Execution surfaces — where fleet work runs

The fleet has three places work can execute: the **laptop**, **GitHub
Actions**, and **Codespaces**. Work is divvied between them by *state
and supervision*, not by which repo it touches:

- If it holds state, needs a rendered secret, or supervises something
  live, it runs on the **laptop**.
- If it is stateless, reproducible, and parallel, it runs in **GitHub
  Actions**.
- If a human or an agent needs to sit inside it and drive it live, it
  runs in a **Codespace**.

Every recurring job in the fleet names its surface when it is created.
When a job seems to belong nowhere, that is a design smell — surface it,
don't quietly run it wherever is convenient.

## The laptop (amd-6) — stateful, secret-bearing, live

The laptop is the fleet's machine of record. It owns:

- **Deploys and activations** — home-manager generations and every
  switch; a deploy is a laptop act, verified from the laptop.
- **Long-running services** — the pm-stack (dispatch, aggregator,
  git-sync), the opencode server, OpenChamber, the mcpx daemon, Kaneo
  and the rest of the pm stack. Services are supervised here, nowhere
  else.
- **Primary clones** — `~/git/*` primaries are deploy sources; work
  happens in worktrees, and a primary's dirt is never discarded by a
  bystander.
- **Secrets in use** — anything needing SOPS/Bitwarden-rendered
  credentials, and anything that must reach the tailnet or the LAN.

Nothing scheduled or stateful may move off the laptop without changing
this document first.

## GitHub Actions — stateless, reproducible, parallel

All fleet repos are public, so hosted runners are free and unlimited.
Actions owns:

- **Clean-room build proofs** — a build that must not be able to see
  the laptop's state (dirty trees, warm caches, staged work) runs here.
- **Scheduled health checks** — cron-driven verification that is pure
  function of a commit (see the umbrella verification below).
- **Container builds** — the `fleet-build` image pipeline
  (`fleet-build-variant.yml`, every 30 min) publishes
  `ghcr.io/developing-today/fleet-build` and advances the umbrella pins.
- **Ad-hoc cross-repo jobs** — through the generic dispatch runners
  below.

Push-triggered workflows in `developing-today/code`,
`developing-today/opencode`, and `developing-today/openchamber` stay
**disabled** (Drew, 2026-11-02); Actions work there is dispatched,
scheduled, or called — never push-triggered.

### The generic runners

Two reusable runners take *repo + command* jobs against an allowlist,
so an agent or a human never re-implements checkout + validation:

| | `fleet-run` | `org-run` |
|---|---|---|
| Home | `dezren39/fleet`, `.github/workflows/fleet-run.yml` | `developing-today/code` |
| Scope | personal / fleet repos | developing-today org repos |
| Triggers | `workflow_dispatch`, `workflow_call` | `workflow_dispatch`, `workflow_call` |

Both share one job model. The `jobs` input is a JSON array of entries
in three shapes:

- **Fan-out** — `{"command": "…", "repos": [{"repo", "ref?", "depth?"}]}`:
  one leg per repo, the same command in each.
- **Together** — `{"command": "…", "together": [{…}, …]}` (≥2 repos):
  exactly one leg; the repos are cloned side-by-side under
  `repos/<basename>` and the command runs once from the workspace
  root, for cross-repo work.
- **Flat** — `{"repo", "ref?", "depth?", "command"}`: exactly one leg.

`ref` is a branch, tag, or SHA (blank = the repo's default branch).
`depth` is the fetch depth (absent = 1, 0 = full history — the escape
hatch for bisection/archaeology). Legs run in parallel with fail-fast
off, each in the published `ghcr.io/developing-today/fleet-build:full`
image, each capped by `timeout_minutes` (5–120, default 60), and the
expanded matrix is capped at 32 legs. `fleet-run` additionally offers a
single-shot dispatch form (`repo` choice + `ref` + `command`).

`fleet-run`'s allowlist is the five core fleet repos —
`developing-today/code`, `developing-today/opencode`,
`developing-today/openchamber`, `dezren39/darwin-nix`, `dezren39/fleet` —
plus the fleet umbrella's public members: `developing-today/zettel`,
`developing-today/.github`, `developing-today/zulip-archive`,
`developing-today/hardware-doc`, `dezren39/zettel`,
`dezren39/hatch`. The umbrella's private members (`dezren39/cairn`,
`dezren39/hatch-personal`) are deliberately **not** on it: no
credential available to Actions can read them, so no Actions job may
pretend to verify them.

### Placement dispatch: `fleet queue dispatch` and `fleet-command`

The generic runners above are the raw workflows. The route agents
actually use day to day is **placement dispatch** in the `fleet`
binary (developed in `developing-today/code`, `pkgs/fleet`):

```sh
fleet queue dispatch --repo <owner/name> --ref <ref> \
  --command '<cmd>' --dispatch --json
fleet queue session status <HANDLE>   # async tracking
fleet queue session result <HANDLE>   # outcome; logs via the run URL
```

Placement picks a host repo for `.github/workflows/fleet-command.yml`
from the surface registry (`pkgs/fleet/fleet-surfaces.json` in the
code repo) by **live load**: it counts active jobs per owner against
the registered concurrency caps — the developing-today org at 20, the
dezren39 account at 40 — and sends the job to the least-loaded
eligible pool. Registered surfaces today are `dezren39/fleet`
(personal, dispatched as the developing-today GitHub App),
`developing-today/fleet` (org), and `developing-today-forks/fleet`
(public targets only), plus a Blacksmith variant of the org surface.

Rules of the road:

- **GitHub-hosted runners are the default.** Blacksmith is a fallback
  inside a configured free-minute budget; paid Blacksmith minutes
  require the explicit `--allow-paid-blacksmith <minutes>` override,
  and `--runner blacksmith` is the only way to pin it.
- **macOS is opt-in** with `--platform macos` (org macOS concurrency
  cap 5); Blacksmith is Linux-only.
- **Caches are keyed for reuse:** the workflow's Actions cache
  defaults to the `fleet-deps-v1` namespace with branch keys and
  default-branch restore keys; `--followup <HANDLE|OWNER/REPO#RUN_ID>`
  keeps a repeat job on the previous run's host and can download its
  `fleet-output` artifact; `--push-nix-cache` publishes a build's
  `./result` closure to the shared fleet Nix (R2) cache.
- Sessions are reconnectable from any seat with the portable
  `OWNER/REPO#RUN_ID` identifier; the run's log is the Actions log
  (`gh run view --log`).

`fleet shell --target actions --repo <owner/name> -- <cmd>` is the
same dispatch through the shell verb (it waits for the result;
`--detach` returns the session handle instead).

**Dispatch-first rule (2026-11-23):** builds, tests, and other
CPU-heavy work are dispatched through this route — push the code,
dispatch against the ref, poll the session, collect the result.
Compiling on an agent sandbox is the wrong default, and the laptop is
the fallback only for jobs that cannot be dispatched (NixOS builds
and activations, stateful or secret-bearing work, a quick
single-binary check). The agent runbook is
`pkgs/fleet/doc/agents/remote-build-and-test.md` in
`developing-today/code`.

#### Laptop-tier provisioning inside a dispatched job (#128)

A dispatched job has no enrolled-seat context — no secrets broker
socket, no session broker, no token files — so the laptop route
tiers cannot resolve their credentials by name the way a seat does
(developing-today/code#15651). The `fleet-command` surface
provisions the tiers a dispatch explicitly opts into, via the
`laptop_tiers` input (comma-separated; blank provisions nothing):

- **T1 (commander)** is provisioned today. The workflow resolves
  the fleet secret `desktop-commander.machine-bearer` by name from
  the repository's Actions secret `DESKTOP_COMMANDER_MACHINE_BEARER`
  and the action's provisioning step
  (`.github/scripts/fleet-tier-provision.sh`) materializes it
  inside the job before the command runs: masked, written to
  `.fleet/tiers/commander-machine-bearer` with mode 0600, and the
  file's path — never the value — exported to the command step as
  `FLEET_COMMANDER_BEARER_FILE`. The value is never a dispatch
  input or a command argument (dispatch commands are visible in
  run metadata; the code-side dispatch boundary refuses commands
  embedding it, code#16161).
- **T2 (http)** is provisioned today (developing-today/code#16368).
  The workflow resolves the fleet secret `fleet.laptop-agent-token`
  by name from the repository's Actions secret `LAPTOP_AGENT_TOKEN`
  and the provisioning step materializes it at the consumer's fixed
  path, `$HOME/tools/laptop-agent-token`, mode 0600, masked, before
  the command runs. The value is never a dispatch input or a
  command argument (the code-side dispatch boundary refuses
  commands embedding it, code#16161).
- **Required setup:** enroll the existing
  `desktop-commander.machine-bearer` value as the
  `DESKTOP_COMMANDER_MACHINE_BEARER` Actions secret on each
  workflow repository that should serve T1 dispatches, and the
  existing `fleet.laptop-agent-token` value as the
  `LAPTOP_AGENT_TOKEN` Actions secret on each that should serve T2
  dispatches, and the existing session-proxy credential as the
  `FLEET_T3_SESSION_PROXY` Actions secret on each that should
  serve T3 dispatches (hands steps; the values move by name only).
  Requesting `t1`, `t2` or `t3` without its secret enrolled fails the
  job at the provisioning step, naming the missing enrollment,
  instead of failing inside the command with an opaque
  "secret unresolved".
- **T3 (ssh)** is provisioned today (developing-today/code#17171).
  The workflow resolves the enrolled seat's session-proxy
  credential by name from the repository's Actions secret
  `FLEET_T3_SESSION_PROXY` and the provisioning step exports it —
  masked first — as `HTTPS_PROXY` into the job environment for
  later steps. The T3 consumer (fleet-proxy's CONNECT helper)
  reads the proxy from its process environment only, so the
  credential travels in runtime env, never as a dispatch input or
  command argument, and is never written to a file on the runner.

The provisioning boundary is regression-covered by
`.github/scripts/test-fleet-tier-provision.sh`.

### Explicit dispatch: `fleet dispatch-test`

`fleet dispatch-test scan|submit|status` is the older explicit route
for work inside a fleet-umbrella submodule: `scan` ranks this repo's
copies (the source plus its fork network) by live Actions load,
`submit --submodule <name> --ref <ref> --commands '<cmds>'` stores
the job in the fleet-dispatch Turso store and dispatches
`fleet-dispatch-test.yml` in the chosen copy, and `status <job-id>`
reads the stored result. Linux, GitHub-hosted, in the same
`fleet-build` container. Prefer placement dispatch for general work;
use this when the job is naturally "run inside submodule X at ref Y".

### The recurring proof: fleet umbrella verification

`.github/workflows/fleet-umbrella-verify.yml` runs **twice daily**
(06:23 and 18:23 UTC) and on dispatch. It is the standing proof that
the split above works:

1. **plan** reads the umbrella's submodule pins off the run's commit.
2. **verify** calls `fleet-run` once per public member, pinned at
   exactly that SHA, shallow: each leg checks the member out and
   asserts `HEAD` equals the recorded pin — the pin resolves, fetches,
   and is current. The private members are verified as *recorded*
   (a full 40-hex pin exists in the tree) and reported as
   recorded-only; if umbrella membership ever drifts from the
   workflow's lists, the plan job fails loudly instead of silently
   dropping a member.
3. **smoke** pulls `ghcr.io/developing-today/fleet-build:full` and
   runs the fleet's own container smoke — the same command the
   variant pipeline gates on — so the published image's defining
   tools (go, git, jq, nix) are proven present.

## Codespaces — interactive and overflow seats

Codespaces are seats, not servers. They are for:

- **Anywhere access** — a full environment from a browser or phone.
- **Disposable per-branch work** — clean-room PR/sweep verification on
  a branch, deleted when the branch merges.
- **Overflow seats** — a live session while the laptop is asleep or
  busy (knowing idle-stop will pause it).

Posture:

- **≤ 3 live codespaces**, default 2-core machine; keys only via
  Codespaces secrets.
- **Delete on merge** — a codespace belongs to a branch, not to a
  person or a project.
- **Idle timeout ~15 minutes**; a codespace that must not stop is a
  laptop job wearing a costume.
- Bounded by the Pro plan's **180 core-hours/month** (90 clock hours
  at 2-core, 45 at 4-core). Steady, scheduled, or daemon work is
  *never* Codespaces work — that is what the laptop and Actions are
  for.

## Routing table

| Job class | Surface | Why |
|---|---|---|
| PR verification / clean-room proof | Actions (`fleet-run` / `org-run` legs) or a Codespace seat | Must not see laptop state; reproducible from the commit |
| Scheduled health checks | Actions cron | Pure function of a commit; free on public repos |
| Ad-hoc cross-repo jobs | Actions (`fleet-run` together / fan-out) | Several repos, one command, no state |
| Deploys & home-manager activations | Laptop | Stateful, secret-bearing, generation-managed |
| Long-running services (pm-stack, opencode, OpenChamber) | Laptop | Supervision and state live here |
| Exploratory / interactive sessions | Codespace (or the laptop's opencode) | A driver sits in it; disposable |
| Anything needing tailnet/LAN or SOPS-rendered secrets | Laptop | Only the laptop holds those keys and routes |

## The forks are mirrors: daily sync + actions-only lockdown

`dezren39/fleet` (this repo) is the only fleet repo of the three that
takes commits. `developing-today/fleet` and
`developing-today-forks/fleet` are mirrors — **actions only**:

- **Daily pull.** `.github/workflows/sync-upstream.yml` is defined
  here, upstream, so it is part of the tree the forks sync (a
  fork-local file would be erased by its own sync). It runs daily
  (04:23 UTC) and on dispatch, and in a fork pulls this repo's `main`
  in: fast-forward when the fork is a strict prefix, a clean merge
  otherwise. A content conflict aborts the merge, fails the run
  loudly, and files an issue here **as the developing.today app** —
  it never force-pushes and never auto-resolves a conflict. In this
  repo the job is a guarded no-op.
  The job is guarded to the two mirror forks only: on every other
  fork of this repo the pull cannot authenticate (the developing.today
  app is not installed there, and the org-level app key belongs to the
  fleet app — #87), so those forks are kept current instead by the
  central push, `.github/workflows/sync-forks.yml` in this repo,
  which offers each push to `main` to every fork via the
  merge-upstream API under the `GHCR_ORG_PAT` classic PAT.
- **The sync runs as the app.** GitHub's ruleset model cannot name
  the GitHub Actions integration as a bypass actor on a repository
  ruleset (it is not part of the owner org), and organization
  rulesets are Team-plan gated. So the sync mints a developing.today
  app installation token (`actions/create-github-app-token`; key in
  the `FLEET_APP_PRIVATE_KEY` secret on the fork repos) and checks
  out / pushes with it. The app token is also what lets a payload
  that touches workflow files land: the plain workflow token is
  refused at push for those, and there is no `workflows` key in the
  `GITHUB_TOKEN` permissions schema.
- **Lockdown.** Each fork's `main` carries an active branch ruleset
  ("main: actions-only (commits happen upstream)") restricting
  creation, update, and deletion and blocking force pushes for
  everyone, with a single bypass: the developing.today app. The
  app lands the forks' own rare direct changes (placement registry,
  convergences) by PR; everything else arrives via the daily pull.
  This repo, the upstream, is deliberately **not** locked.

## Fleet command dispatch

The current dispatch-only entry point is `.github/workflows/fleet-command.yml`. It runs commands submitted by `fleet queue dispatch` / `repo-queue dispatch`; it does not start from pull-request or main-branch CI. It restores the Fleet Rust/Go dependency caches, can restore a previous `fleet-output` artifact, and publishes new output under `target/fleet-output/`. See the developing-today/code `doc/fleet-execution-handoff.md` for commands, placement policy, followups, and authentication requirements.
