# Lane Operating Rules — Fresh Sessions, Direct GitHub Fallback, and Parallel DAGs

Every new session booting into a fleet lane — including lanes that were **not**
the originating lane that initially set up the Nix scripts or environment —
follows these operating rules.

## 1. Fresh-lane portability & feedback into `developing-today/fleet`

- Never assume a lane inherits undocumented local tweaks from whichever lane
  originally bootstrapped Nix, caches, or tooling.
- Whenever a session discovers a reusable setup fix, Nix/shell workaround,
  operational best practice, or failure mode, **implement and commit that fix
  back into `developing-today/fleet`** (and the relevant repo skills/runbooks)
  so future fresh lanes inherit it automatically.

## 2. Direct GitHub fallback when intake is degraded or trending dry

Do not stall when `fleet agent next` fails, the laptop is unavailable, or the
shortlist is not yet empty but looks likely to run dry soon.

Query GitHub directly (`gh issue list` / `gh search issues`), using priority
labels (`priority/critical`, `priority/expedite`, `priority/high`) to find
high-priority work first.

### Prioritized search buckets & work variety

Run searches across **all five buckets** and pull a little from each so a
healthy variety of work moves forward, preferring them in this order:

1. **Designs & unlocking foundation slices.**
   - Fully settle design issues (which generate downstream tickets).
   - Land the first implementation steps of a design's plan — those early
     slices unlock many parallel downstream jobs.
2. **Real, self-contained, gotcha-free features.**
   - Concrete, end-to-end implementable features with clear acceptance criteria
     and no hidden external blockers (for example, playable apps/games on
     `id-world` / CLI / WASM platforms, or self-contained simulations and
     tools).
3. **Narrow, composable Fleet subcommands.**
   - Implement a focused `fleet` subcommand that calls existing features in a
     specific order from specific call sites and documents the subcommand.
4. **Issue-graph & blocker hygiene audits.**
   - Audit open issues for missing or incomplete multiple blockers, children,
     siblings, labels, or vague blockers that say `"blocked"` without
     explaining why.
   - For each issue audited:
     - explain *why* it is blocked and verify whether it truly is blocked;
     - unblock it directly if the block is stale or false;
     - sharpen underspecified scope and acceptance criteria;
     - split partially blocked work into an unblocked issue covering everything
       doable now plus a narrow blocked ticket linking the original as parent;
     - split one large multi-part issue into multiple independent sibling
       issues (e.g., 1 → 5) whenever the sub-parts are genuinely independent
       and can be worked concurrently by one or multiple workers.
5. **Backup-path audits.**
   - Audit backup paths involving **Cloudflare**, **Turso**, the **laptop**,
     and your own environment for major risks, improvements, or wasted /
     duplicated backups.
   - If an issue is small and safe to fix immediately, solve it right away and
     document the switch/change made.
   - If an issue is large and requires research and design, file a
     critical-priority issue and enqueue it immediately.

## 3. Parallel DAGs & multi-blocker discipline

- **Never build artificial straight lines.** When creating designs,
  implementation plans, or issue graphs, add a hard blocker only when step B
  genuinely requires step A's output, interface, or shared file. Keep
  independent work parallelizable across multiple workers.
- **Support multiple blockers per issue everywhere.** Ensure every design
  record, implementation plan, issue template, and queue/tooling surface
  supports **multiple issues blocking a single issue** (fan-in DAG edges) and
  states *why* each blocker blocks the target.
