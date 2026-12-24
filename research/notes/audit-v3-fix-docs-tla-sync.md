# Audit v3 FOLLOW-UP — docs/spec sync (`fix/docs-tla-sync`, F4)

| | |
|---|---|
| Status | **pass 1 done** (TLC 8/8; pass 2 — F2 `scope`/`pgid`, F3 `scope` enforcement — pending the merged notes) |
| Owner | docs-tla-sync subagent (pi `zai/glm-5.4`, terminal `t1jj`); orchestrator `t1fs` |
| Last updated | 2026-12-24 |
| Depends on | `/home/thragg/cache/audit-fix-followup-prompt.md` (F4; the owner decision, `research/notes/OWNER-DECISIONS.md` §E row 72), `research/notes/ROOT-CORE-SUMMARY.md` §16/§16.4, `research/notes/audit-v3-fix-{service,git,acp,pdf,img-archive,ext}.md`, `research/notes/core-audit-v3-BLOCKER.md` |
| Branch / worktree | `fix/docs-tla-sync` @ `/home/thragg/nsh/scode-wt-fix-docs-tla-sync` (cut from `master` `2dca108`) |

Verified = read in the worktree (`2dca108`, same code as `master` at the cut) or run on this box: Linux 6.12, Java 21.0.11,
tla2tools 2.19 (`TLA2TOOLS_JAR=/home/thragg/nsh/scode/specs/tla/tla2tools.jar`, the jar is gitignored), `JAVA_TOOL_OPTIONS=-Xmx1g`,
`TMPDIR=$HOME/cache/tmp`. No cargo, no code edit, no UI/NSH file. Owned and touched: `docs/ARCHITECTURE-EXTENSIONS.md`,
`specs/tla/ServiceLifecycle.tla` + `.cfg`, `specs/tla/AcpApproval.tla` + `.cfg`, `specs/tla/README.md`, `specs/tla/MUTATION.md`,
`specs/tla/nightly/{README.md,ServiceLifecycle.two-docs.cfg}`, `research/notes/core-ext-host.md`, `research/notes/core-acp.md`,
`research/notes/OWNER-DECISIONS.md`, this note.

**Gate:** `cd specs/tla && ./run.sh` → exit 0, **8 / 8** green. Pass 1 final run (`~/cache/tmp/docs-tla-sync-logs/tlc-pass1-final.log`): AcpApproval
**5 428 / 2 882** (was 66 / 40) · AcpCatalog 40 / 24 · DocSync 363 / 114 · ExtRpc 848 / 227 · LspSync 13 701 / 2 461 · SaveWatch
6 564 / 1 202 · SearchCancel 126 / 28 · ServiceLifecycle **35 487 / 6 212** (was 11 912 / 2 337). Baseline on the untouched specs
before any edit: 8 / 8 with the README's counts (`~/cache/tmp/docs-tla-sync-logs/tlc-base.log`). Mutation checks: 14 / 14 killed (`specs/tla/MUTATION.md`).

**Red-first for a docs/spec pass.** There is no code to break; "red" is (a) for every doc statement the stale line it replaces
plus the code evidence (file:line) that contradicted it, and (b) for every new or changed invariant a mutant that TLC must
kill (`~/cache/tmp/docs-tla-sync-logs/mut-docs-tla-sync.py`, run on copies under `$TMPDIR/tla-mut-docs-tla-sync`, never `/tmp`). "Green" is the
TLC run above and the edited files parsing.

## Items

| id | file:line after | fix | test | red → green evidence |
|---|---|---|---|---|
| §2 C3 git trust | `docs/ARCHITECTURE-EXTENSIONS.md:35` (C3 row), `:39-47` (§2.1) | §2.1 "Per-Service Trust Gates": `open { root, trusted }`; untrusted = gix only, `gitVersion: null`, data ops `E_PERMISSION "repository not trusted"`; trusted = `-c log.showSignature=false`, `--literal-pathspecs`, every `filter.<driver>.*` blanked (enumerated at open) | read | red: the row said only "child self-sandbox"; `research/notes/core-git.md:181` "recorded, not enforced" — contradicted by `services/scode-git/src/service.rs:146,186` (`open` reads `trusted`, `trusted_mut()` gates 6 ops), `src/git.rs:68-79,263-284` (`audit-v3-fix-git.md` C1: spy `git` runs 0 times before trust) → green: §2.1 table |
| §5.2 `diff_text` | `docs/ARCHITECTURE-EXTENSIONS.md:141-160` (frame table), §5.4 archive/img tables | the old "text/structured services send `payload_len = 0`" replaced by the payload-kind table; `diff_text` returns `{ path, staged, binary, truncated, len, sizeBytes, patch }` — the patch is `result.patch` JSON (rides in the payload when large), never raw payload bytes | read | red: `services/scode-git/src/service.rs:9,329-330` (`patch` in `result`; `audit-v3-fix-git.md` follow-up 1 asked for exactly this line) → green |
| §5.2 payload_json | `docs/ARCHITECTURE-EXTENSIONS.md:141-160`, `:172-181` rule 1 | `payload_json: "params" \| "result"` (field moved into the payload, absent from the header); pixel frames never split | read | red: `crates/scode-service/src/frame.rs:30,114,150` (`PAYLOAD_JSON`, `with_json_field`, `reassemble`) absent from the doc → green |
| §5.2 `started` + deadline | rule 3 | `{"id","gen","started":true}` before dispatch; deadline from the notice (from the write when a service never announces); `Channel::recv_reply()` | read + TLC (spec below) | red: `crates/scode-service/src/supervisor.rs:322-340,804,1293` (`mark_started`, `deadline`), `wire.rs:347-360` → green |
| §5.2 reply-too-large + capped errors | rule 2 | `MAX_ERROR_MESSAGE = 4096`, `MAX_ERROR_DETAIL = 16 384`, code kept; fallback `E_UNSUPPORTED "reply too large"` same id/gen, service up | read | red: `crates/scode-service/src/wire.rs:79-91`, `child.rs:419-449` → green |
| §5.2 cancel by `bump_gen`/loop | rule 4 | waiters released on the host; `cancel { gen }` via `try_send_frame` (never blocks, best effort); answered by the loop (`{ cancelled }`, `CancelHook`); stale replies dropped | read + TLC (spec below) | red: `supervisor.rs:286-302` (`bump_gen`), `:376-398`, `child.rs:194-200,315-328` → green |
| §5.2 spawn failure, framing refusal, close race, EINTR, identity | rules 5–7 | thread-start failure → service taken back, key free, `E_IO`; unframable request → `E_PARSE`, not sent; request racing close → `E_CANCELLED "service closed"`; EINTR retried; `Launch::with_identity` | read + TLC (spec below) | red: `supervisor.rs:762-798` (`discard`), `:817-830`, `:856`, `channel.rs:289` → green |
| §5.2 memory limit | rule 8 | `systemd-run --user --scope … -p MemoryMax=N`, probe at `Supervisor::new`, `Applied` / `MemtagOnly`, never refuses a spawn | read | red: the doc said "cgroup v2 `memory.max` when available"; `crates/scode-service/src/cgroup.rs:6,23-48,96-150`, `supervisor.rs:559-585,658-666` → green |
| §5.2 CLOEXEC (M10 option 1) | rule 9, §6.3 orphan row | invariant stated; `MSG_CMSG_CLOEXEC` on received fds; no `pre_exec` | read | red: `channel.rs:224`, `research/notes/core-audit-v3-BLOCKER.md` (option 1 chosen by `/home/thragg/cache/audit-fix-followup-prompt.md` F2) → green; the `/proc/self/fd` integration test is F2's (pass 2) |
| §5 archive | `docs/ARCHITECTURE-EXTENSIONS.md:195-208` (§5.4 archive table) | flat sorted index (`Listing`), `tree`/`list` `truncated`, `MAX_TREE_NODES = 100 000`, `REPLY_BUDGET = 8 MiB`, ≤ 32 MiB for 200 001 nodes, inflate position kept, no ratio refusal, truncated deflate `E_PARSE` | read | red: `services/scode-archive/src/caps.rs:28,37`, `listing.rs:242,368-405`, `service.rs:5-13` → green |
| §5 img | `:210-216` (img table) | `tiles` reply `{ tiles, truncated, … }`, `MAX_TILES = 16 384`, viewport-only plan, `MAX_DIMENSION = 2^31 − 1` refusal | read | red: `services/scode-img/src/tiles.rs:97-145`, `header.rs:10-11,180-185`, `main.rs:262-269` → green |
| §5.3 pdf | `:218-230` (pdf table + memory discipline) | `find` reply (`rects`, caret `range`, `previewCut`), `open` `encrypted`/`passwordRejected`/`wasEncrypted`/`exactSizes` (20 000 pages), `truncated`/`textTruncated`, three backstops (256 MiB decoded, 512 MiB live with caches freed first, 1 GiB allocator hard cap), `MAX_RENDER_BYTES` | read | red: `services/scode-pdf/src/open.rs:17-20,73-77,101-110`, `search.rs:33,252-266`, `text.rs:17-35,73,96-97,154-155`, `memory.rs:31-46`, `render.rs:23,136-144` → green |
| §6.3 sandbox as built | `:252-264` | font dirs by explicit grant, Landlock scopes, seccomp list, systemd scope, deadline from `started`, CLOEXEC invariant; `scode-acp` unsandboxed exception | read | red: `audit-v3-fix-service.md` M11/M13 + LOW `~` font dirs; `research/notes/core-acp.md` "No self-sandbox" → green |
| §6.3/§6.4 ACP | `:266-294` | non-blocking `prompt` (`running`), streaming `events`, `permission`/`answer` queue, `cancel` = `bump_gen`, error turns in `events`, 3 threads; permission screen table (no target → Ask, every target resolved, symlinks, `command` → Ask) | read + TLC (spec below) | red: `services/scode-acp/src/service.rs:1-31`, `permission.rs:281-360`, `turn.rs:757-800,1081-1109`, `main.rs:26` → green |
| §6.4 extensions | `:296-304` | receipts carry `digest`; `INSTANTIATION_EPOCH_TICKS` gone (instantiation under the activation budget); 1 MiB document in one frame; store memory cap; cancelled broadcast; `REPLY_GRACE` | read | red: `crates/scode-ext/src/receipt.rs:62,183`, `grep -rn INSTANTIATION_EPOCH_TICKS` → 0 hits, `audit-v3-fix-ext.md` M31/M32/Imp #4 → green |
| §7.2 Flow B | `:318-328` | steps 3 and 6 name the as-built `open` / `find` shapes | read | red: old `{ pageCount, pages, outline, encrypted }` / `{ page, range, preview }` → green |
| `core-ext-host.md` | D12 (`:70`), D16–D20 (`:74-78`) | D12 superseded (one frame up to `max_payload`), digest, instantiation budget, scope not enforced (F3), cancelled broadcast, `REPLY_GRACE` | read | red: D12 said "the child loop discards payloads" — false since `b33cab9` → green |
| `core-acp.md` | wire table (`:57-63`), Concurrency, Kill path, Permission screen, Events, TLA+, residuals | serial loop → `run_concurrent` protocol; symlink/no-target rules; TLA+ counts and mutations | read | red: "Concurrency … `child::run` was used", "no target → read-only `Allow`", "Symlinks … **not** resolved" → green (old text kept in italics as *Was*) |
| `ServiceLifecycle.tla` | `:68` Fault, `:86` Spawn, `:99` SpawnFail, `:108` Request, `:117` Started, `:128` Reply, `:150` BumpGen, `:161` CancelNotice, `:210` Timeout, `:294-310` new invariants | `started`/`announces`/`registered` variables; `SpawnFail`, `Started`, `CancelNotice` actions; `Timeout` needs `started`; every existing action and invariant kept (`OutsideRoot…` n/a); cfg +5 invariants | TLC + 6 mutations | red (baseline model): `Timeout(d, id)` enabled right after `Request` — the M14 queue-time bug, no spawn-failure path, cancel had no loop-level action → green: 35 487 / 6 212; mutants 1–6 killed (`MUTATION.md`) |
| `AcpApproval.tla` | `:61` QueueRequest, `:68` UpdateWhileOpen, `:75-104` Deny/AutoAllow/Ask/Answer, `:106` OpenQueued, `:115` Resume, `:163-177` invariants | `targets` resolved set (no target → Ask even under `autoApprove`; any outside → Deny), `autoApprove`, queued requests, updates while open, `allowed`/`written` counters; stray heredoc text after `====` removed; cfg +3 invariants | TLC + 8 mutations | red (baseline model): `RequestPermission` only with `permission = "absent"`, scalar `target`, `no target` unrepresentable, `AutoAllow` without a target guard → green: 5 428 / 2 882; mutants 7–14 killed (`MUTATION.md`) |

## Spec changes in detail (what a reader of the `.tla` files needs)

**`ServiceLifecycle.tla`.** New variables `started[d] ⊆ Ids` (jobs the service announced it began; for a service that never
announces `Request` marks the job started at once — the deadline then counts from the write, as in the code's
`waiter.deadline(enqueued)`), `announces[d] ∈ BOOLEAN` (chosen at `Spawn`: `child::run*` writes the notice), `registered[d] ∈
BOOLEAN` (threads started since the last spawn). New actions `Started(d, id)`, `CancelNotice(d)` (the loop answers the cancel and
unwinds old-generation work without a reply; no waiter exists for it), `SpawnFail(d)` (`Spawning → Closed`, nothing else changes:
the child is killed and reaped by the spawner or the running reader, the timer thread is not involved). `Reply` needs `started`;
`Timeout` needs `started`; `Fault`/`Close` clear `started`. Invariants kept verbatim: `TypeOK` (+3 conjuncts), `PendingWasSent`,
`NoReplayWithoutRelease`, `StaleNeverDelivered`, `QuarantineIsSticky`, `SettledOnce`, `ReaperOnlyWhenActive`,
`OneProcessPerDocument`, `HiddenTimerBounded`; properties unchanged. New invariants: `StartedInflight`, `DeadlineAfterStart`
(`ENABLED (Timeout(d, id)) ⇒ id ∈ started[d]` — TLC evaluates `ENABLED` of an action in an invariant; the `<A>_vars` form does not
parse under `ENABLED`, verified with a scratch probe), `NoStaleWaiter`, `QuarantineIsFlagged`, `QuarantineOnlyAfterRegister`.
Constants unchanged (`Docs = {0}`, `MaxGen = 2`, `MaxReq = 2`, `HiddenLimit = 3`).

**`AcpApproval.tla`.** `target` → `targets ∈ SUBSET {"inside","outside"}` (the *resolved* targets), `autoApprove` chosen at
`StartTurn`, `requests`/`answers`/`queued ∈ 0..1`/`updates ∈ 0..2`, `allowed`/`written` counters replace the `written` flag (one tool
per allow). `AutoAllow` needs `targets ≠ {}`, all inside, and (`tool = "read"` ∨ `autoApprove`); `Ask` covers no-target and
non-read-only inside; `Deny` any outside. `QueueRequest` (≤ 1 queued, ≤ 2 requests a turn), `UpdateWhileOpen`, `OpenQueued` (the
queued request opens with fresh targets and no decision); `Finish` needs `queued = 0` (an open or queued request at prompt end is a
violation in the code, so the turn errors instead). Invariants kept: `TypeOK` (+ conjuncts), `CancelledEndsTurn`, property
`NoWriteAfterCancel`. Changed because the model changed: `NoWriteWithoutDecision = written ≤ allowed` (the single-request form
`written ⇒ decision ∈ {auto_allow, allow} ∧ permission = "closed"` cannot hold once a second request opens after tool 1 ran),
`OutsideRootNeverAsked = (pending ∧ asked) ⇒ ∀ t ∈ targets: t = "inside"` (a no-target request *is* asked by design — that is H8 —
so `targets ≠ {}` had to go; "never asked about an outside target" is what the name promises), `DecisionAnsweredOnce` per request
(`answers ≤ requests ≤ 2`, `pending ⇒ answers < requests`, host decision ⇒ ≥ 1 answer). New: `AutoAllowNeedsInsideTarget`,
`UpdateIsNotFatal`, `QueueIsNotFatal`. No constants.

## Protocol (pass 1 — copy for a doc writer; pass 2 appends `scope`/`pgid`)

See `docs/ARCHITECTURE-EXTENSIONS.md` §5.2 "Protocol rules as built" (1–9), §5.4 (archive, img, pdf reply shapes with bounds), §6.4
(ACP turn protocol table, permission screen table, extension host table), §2.1 (git/acp trust gates). Compatibility: every change
is additive on the wire — a `started` notice frame hosts must skip (`Channel::recv_reply()`), `payload_json` on frames over 64 KiB,
optional `trusted` on git `open` (default `false`: an old host gets `E_PERMISSION` on data ops until it re-sends `open { trusted: true }`),
`cancel` answered by the loop (`{ cancelled }`), ACP `prompt` returning `running` (a host that does not follow `events` sees no
result), `diff_text`'s patch in `result.patch`.

## TLC results per spec (pass 1 final, `./run.sh` exit 0)

| Spec | Result | States (generated / distinct) | Changed |
|---|---|---|---|
| `AcpApproval` | green | 5 428 / 2 882 (depth 14) | yes |
| `AcpCatalog` | green | 40 / 24 | no |
| `DocSync` | green | 363 / 114 | no |
| `ExtRpc` | green | 848 / 227 | no |
| `LspSync` | green | 13 701 / 2 461 | no |
| `SaveWatch` | green | 6 564 / 1 202 | no |
| `SearchCancel` | green | 126 / 28 | no |
| `ServiceLifecycle` | green | 35 487 / 6 212 | yes |

## Not reproduced / disproved

| item | proof | changed? |
|---|---|---|
| `specs/tla/ServiceLifecycle.tla` "models `cancel` as a request answered by the service" (`audit-v3-fix-acp.md` follow-up 1) | read: the baseline spec had no `Cancel` request action; `BumpGen` already released waiters on the host. What was missing is the loop-level handling (now `CancelNotice`) and the `started`-anchored deadline | spec changed anyway (the other two items) |
| `ENABLED <A>_vars` under TLC | disproved as a syntax: parse error "Encountered … token `<`"; `ENABLED (A)` parses and behaves as enabledness-of-action (probe: a wrong predicate violated at the state where the action was enabled) | — |
| ACP "a command in `rawInput` is never auto-approved" as a universal statement | not quite: `permission::decide` checks `read_only` before `command`, so a read-only *kind* with a `command` is allowed (`services/scode-acp/src/permission.rs:345-357`; the H8 test uses `edit` and `execute`) | no code (follow-up 2); the spec header says commands are not modelled |

## Follow-ups

1. **Pass 2 of this sync** (when `research/notes/audit-v3-fix-svc-m10-m16-m17.md` and `audit-v3-fix-ext-scope.md` are on `master`):
   §5.2 optional cancel `scope` (`cancel { gen, scope }`, `ServiceHandle::cancel_scope`), `pgid`/`pgid_clear` notices, §6.4 extension
   `scope` enforcement (matcher grammar, enforcement point, `workspaceId`), the M10 `/proc/self/fd` integration test; the specs' scoped
   cancel and process-group cleanup; README counts.
2. **ACP screen order (`services/scode-acp/src/permission.rs:345-357`, not my file):** `decide` returns `Allow` for a read-only `kind`
   before it looks at `command`; swapping the two checks makes "a command is never auto-approved" unconditional (one-line change plus a
   test with `evaluate(Some("read"), Some("read"), &["src/x"], Some(&json!({"command": "x"})), true, roots)`). LOW.
3. **Nightly `ServiceLifecycle.two-docs.cfg`:** gained the five new invariants; not re-run in pass 1 (CI bounds grew 3×; the two-document
   run took 31 min before). Run it in the background before the next release claim.
4. **`research/notes/core-git.md:181`** ("recorded, not enforced") is superseded by §2.1; the note is `fix/git`'s file — one line for
   its owner.
