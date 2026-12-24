---------------------------- MODULE ServiceLifecycle ----------------------------
EXTENDS Integers, TLC, FiniteSets

\* C3 service lifecycle: spawn, request/reply, started notice, generation cancel, hide timer,
\* close, crash/deadline quarantine, spawn failure, explicit release, self-exiting reaper
\* (docs/ARCHITECTURE-EXTENSIONS.md 5.2 and 6; crates/scode-service/src/supervisor.rs).
\* Actions are named after the Rust functions they model:
\*   Spawn / Register     -> Supervisor::spawn / the threads started (Closed -> Spawning -> Active);
\*                           `announces` says whether the service writes the started notice
\*                           (child::run and child::run_concurrent do, right before dispatch)
\*   SpawnFail            -> Supervisor::spawn + discard: the reader or timer thread could not
\*                           start; the child is killed and reaped, the key stays free, nothing
\*                           is quarantined, the caller gets E_IO
\*   Request              -> Supervisor::request (one waiter per id; a request id is sent at most once)
\*   Started              -> reader thread: the service's {"id","gen","started":true} notice
\*   Reply                -> reader thread read_loop settles a waiter with a current-gen reply
\*   BumpGen              -> ServiceHandle::bump_gen: gen + 1, older waiters released at once with
\*                           E_CANCELLED, a best-effort `cancel { gen }` written (never blocks)
\*   CancelNotice         -> child::run_concurrent: the service's main loop answers the cancel and
\*                           fires the CancelHook; stale work is unwound without a reply (no waiter)
\*   DropStale            -> reader thread: a late reply with reply.gen < gen is dropped
\*   Hide / Show          -> Supervisor::hide / Supervisor::show (single-shot timer)
\*   HideTimer / Stop     -> timer thread ticks; at HiddenLimit the hidden service is stopped
\*   Close                -> Supervisor::close (socket EOF, kill_grace, killpg)
\*   Reaped               -> reader thread finish(): process reaped, kill_grace no longer pending
\*   Crash / Timeout      -> fault(): Quarantined, every waiter errored once, killpg; the
\*                           deadline counts from Started, or from the write when the service
\*                           never announces
\*   ReleaseQuarantine    -> Supervisor::release_quarantine (the only way out of Quarantined)
\*   ReaperStart/ReaperExit -> timer thread exists while a process is running or a kill is pending
\*
\* Time: one tick = 10 s; HiddenLimit = 3 models the 30 s hidden-tab shutdown.
\* A request id is sent at most once (never replay); a waiter gets exactly one outcome.

CONSTANTS Docs, MaxGen, MaxReq, HiddenLimit

Ids == 1..MaxReq
Gens == 0..MaxGen
Ticks == 0..HiddenLimit
Live == {"Spawning", "Active", "Hidden"}
Running == {"Active", "Hidden"}

VARIABLES state, gen, timer, pending, inflight, started, announces, registered, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper

vars == <<state, gen, timer, pending, inflight, started, announces, registered, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper>>

Init ==
  /\ state = [d \in Docs |-> "Closed"]
  /\ gen = [d \in Docs |-> 0]
  /\ timer = [d \in Docs |-> 0]
  /\ pending = [d \in Docs |-> {}]
  /\ inflight = [d \in Docs |-> {}]
  /\ started = [d \in Docs |-> {}]
  /\ announces = [d \in Docs |-> FALSE]
  /\ registered = [d \in Docs |-> FALSE]
  /\ sendCount = [d \in Docs |-> [id \in Ids |-> 0]]
  /\ reqGen = [d \in Docs |-> [id \in Ids |-> 0]]
  /\ deliveredGen = [d \in Docs |-> [id \in Ids |-> -1]]
  /\ errorCount = [d \in Docs |-> [id \in Ids |-> 0]]
  /\ unreleased = [d \in Docs |-> FALSE]
  /\ reaping = [d \in Docs |-> FALSE]
  /\ reaper = FALSE

Open(d) == state[d] \in Running

\* Every pending waiter gets exactly one structured error, the key is quarantined
\* (first reason wins) and the process group is killed (killpg).
Fault(d, why) ==
  /\ errorCount' = [errorCount EXCEPT ![d] = [id \in Ids |-> errorCount[d][id] + IF id \in pending[d] THEN 1 ELSE 0]]
  /\ pending' = [pending EXCEPT ![d] = {}]
  /\ inflight' = [inflight EXCEPT ![d] = {}]
  /\ started' = [started EXCEPT ![d] = {}]
  /\ state' = [state EXCEPT ![d] = "Quarantined"]
  /\ timer' = [timer EXCEPT ![d] = 0]
  /\ unreleased' = [unreleased EXCEPT ![d] = TRUE]
  /\ reaping' = [reaping EXCEPT ![d] = TRUE]
  /\ UNCHANGED <<gen, sendCount, reqGen, deliveredGen, reaper, announces, registered>>

\* ---- actions ----

Spawn(d) ==
  /\ state[d] = "Closed"
  /\ state' = [state EXCEPT ![d] = "Spawning"]
  /\ registered' = [registered EXCEPT ![d] = FALSE]
  /\ \E a \in BOOLEAN: announces' = [announces EXCEPT ![d] = a]
  /\ UNCHANGED <<gen, timer, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper>>

\* spawn() starts the timer thread under the state lock before returning the handle.
Register(d) ==
  /\ state[d] = "Spawning"
  /\ state' = [state EXCEPT ![d] = "Active"]
  /\ registered' = [registered EXCEPT ![d] = TRUE]
  /\ reaper' = TRUE
  /\ UNCHANGED <<gen, timer, pending, inflight, started, announces, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping>>

\* The reader or timer thread could not start: spawn() takes the service back (discard).
\* The child is killed and reaped by the spawner or by the running reader, never through the
\* timer thread, so no kill is pending; the key stays free and nothing is quarantined.
SpawnFail(d) ==
  /\ state[d] = "Spawning"
  /\ state' = [state EXCEPT ![d] = "Closed"]
  /\ UNCHANGED <<gen, timer, pending, inflight, started, announces, registered, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper>>

Request(d, id) ==
  /\ Open(d)
  /\ id \in Ids
  /\ sendCount[d][id] = 0
  /\ pending' = [pending EXCEPT ![d] = @ \cup {id}]
  /\ inflight' = [inflight EXCEPT ![d] = @ \cup {id}]
  \* A service that never announces is timed from the write: its job counts as started at once.
  /\ started' = [started EXCEPT ![d] = IF announces[d] THEN @ ELSE @ \cup {id}]
  /\ sendCount' = [sendCount EXCEPT ![d][id] = @ + 1]
  /\ reqGen' = [reqGen EXCEPT ![d][id] = gen[d]]
  /\ UNCHANGED <<state, gen, timer, announces, registered, deliveredGen, errorCount, unreleased, reaping, reaper>>

\* The service announced that it began the job; from here the request's deadline runs.
Started(d, id) ==
  /\ announces[d]
  /\ id \in inflight[d]
  /\ reqGen[d][id] = gen[d]
  /\ id \notin started[d]
  /\ started' = [started EXCEPT ![d] = @ \cup {id}]
  /\ UNCHANGED <<state, gen, timer, pending, inflight, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

\* Current-generation reply reaches its waiter.
Reply(d, id) ==
  /\ id \in inflight[d]
  /\ id \in pending[d]
  /\ reqGen[d][id] = gen[d]
  /\ id \in started[d]
  /\ pending' = [pending EXCEPT ![d] = @ \ {id}]
  /\ inflight' = [inflight EXCEPT ![d] = @ \ {id}]
  /\ started' = [started EXCEPT ![d] = @ \ {id}]
  /\ deliveredGen' = [deliveredGen EXCEPT ![d][id] = gen[d]]
  /\ UNCHANGED <<state, gen, timer, sendCount, reqGen, errorCount, unreleased, reaping, reaper, announces, registered>>

\* A late reply with reply.gen < gen is dropped on the reader thread; its waiter was
\* already released by BumpGen (or by a fault/close).
DropStale(d, id) ==
  /\ id \in inflight[d]
  /\ reqGen[d][id] < gen[d]
  /\ inflight' = [inflight EXCEPT ![d] = @ \ {id}]
  /\ started' = [started EXCEPT ![d] = @ \ {id}]
  /\ UNCHANGED <<state, gen, timer, pending, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

\* The host cancels: no request to the service's worker and no waiter for the cancel
\* itself. Older waiters are released here, at once; the `cancel { gen }` notice is
\* best effort (dropped when the socket is full or a write is in progress), because the
\* reader drops stale replies anyway.
BumpGen(d) ==
  /\ Open(d)
  /\ gen[d] < MaxGen
  /\ gen' = [gen EXCEPT ![d] = @ + 1]
  /\ pending' = [pending EXCEPT ![d] = {id \in pending[d] : reqGen[d][id] = gen[d] + 1}]
  /\ errorCount' = [errorCount EXCEPT ![d] = [id \in Ids |-> errorCount[d][id] + IF id \in pending[d] /\ reqGen[d][id] < gen[d] + 1 THEN 1 ELSE 0]]
  /\ UNCHANGED <<state, timer, inflight, started, sendCount, reqGen, deliveredGen, unreleased, reaping, reaper, announces, registered>>

\* The service's main loop (child::run_concurrent) took the cancel off the socket: it
\* answers { cancelled } and fires the CancelHook, so work of older generations is
\* unwound and no reply for it will ever come.
CancelNotice(d) ==
  /\ Open(d)
  /\ \E id \in inflight[d]: reqGen[d][id] < gen[d]
  /\ inflight' = [inflight EXCEPT ![d] = {id \in inflight[d] : reqGen[d][id] = gen[d]}]
  /\ started' = [started EXCEPT ![d] = {id \in started[d] : reqGen[d][id] = gen[d]}]
  /\ UNCHANGED <<state, gen, timer, pending, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

Hide(d) ==
  /\ state[d] = "Active"
  /\ state' = [state EXCEPT ![d] = "Hidden"]
  /\ timer' = [timer EXCEPT ![d] = 0]
  /\ UNCHANGED <<gen, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

\* One tick (10 s) of the hidden timer.
HideTimer(d) ==
  /\ state[d] = "Hidden"
  /\ timer[d] < HiddenLimit
  /\ timer' = [timer EXCEPT ![d] = @ + 1]
  /\ UNCHANGED <<state, gen, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

Show(d) ==
  /\ state[d] = "Hidden"
  /\ state' = [state EXCEPT ![d] = "Active"]
  /\ timer' = [timer EXCEPT ![d] = 0]
  /\ UNCHANGED <<gen, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, reaper, announces, registered>>

\* Close (tab closed or hidden timer expired): waiters released with E_CANCELLED, kill_grace armed.
Close(d) ==
  /\ Open(d)
  /\ state' = [state EXCEPT ![d] = "Closed"]
  /\ timer' = [timer EXCEPT ![d] = 0]
  /\ pending' = [pending EXCEPT ![d] = {}]
  /\ inflight' = [inflight EXCEPT ![d] = {}]
  /\ started' = [started EXCEPT ![d] = {}]
  /\ errorCount' = [errorCount EXCEPT ![d] = [id \in Ids |-> errorCount[d][id] + IF id \in pending[d] THEN 1 ELSE 0]]
  /\ reaping' = [reaping EXCEPT ![d] = TRUE]
  /\ UNCHANGED <<gen, sendCount, reqGen, deliveredGen, unreleased, reaper, announces, registered>>

Stop(d) ==
  /\ state[d] = "Hidden"
  /\ timer[d] = HiddenLimit
  /\ Close(d)

Crash(d) ==
  /\ Open(d)
  /\ Fault(d, "crash")

\* The request's wall deadline expired: it counts from Started, or from the write for a
\* service that never announces. Time queued behind earlier requests is not counted.
Timeout(d, id) ==
  /\ Open(d)
  /\ id \in pending[d]
  /\ id \in started[d]
  /\ Fault(d, "deadline")

ReleaseQuarantine(d) ==
  /\ state[d] = "Quarantined"
  /\ state' = [state EXCEPT ![d] = "Closed"]
  /\ unreleased' = [unreleased EXCEPT ![d] = FALSE]
  /\ UNCHANGED <<gen, timer, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, reaping, reaper, announces, registered>>

\* The reader thread has reaped the process (EOF exit, or kill_grace then killpg).
Reaped(d) ==
  /\ reaping[d]
  /\ state[d] \notin Live
  /\ reaping' = [reaping EXCEPT ![d] = FALSE]
  /\ UNCHANGED <<state, gen, timer, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaper, announces, registered>>

\* A close or kill that races the timer thread's exit restarts it.
ReaperStart ==
  /\ ~reaper
  /\ \E d \in Docs: reaping[d]
  /\ reaper' = TRUE
  /\ UNCHANGED <<state, gen, timer, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, announces, registered>>

\* Zero idle: the timer thread exits once nothing is running and nothing is being reaped.
ReaperExit ==
  /\ reaper
  /\ \A d \in Docs: state[d] \notin Running /\ ~reaping[d]
  /\ reaper' = FALSE
  /\ UNCHANGED <<state, gen, timer, pending, inflight, started, sendCount, reqGen, deliveredGen, errorCount, unreleased, reaping, announces, registered>>

Stutter == UNCHANGED vars

Next ==
  \/ \E d \in Docs: (Spawn(d) \/ Register(d) \/ SpawnFail(d) \/ Hide(d) \/ Show(d) \/ Close(d) \/ Stop(d) \/ Crash(d) \/ BumpGen(d) \/ CancelNotice(d) \/ HideTimer(d) \/ ReleaseQuarantine(d) \/ Reaped(d))
  \/ \E d \in Docs, id \in Ids: (Request(d, id) \/ Started(d, id) \/ Reply(d, id) \/ DropStale(d, id) \/ Timeout(d, id))
  \/ ReaperStart \/ ReaperExit \/ Stutter

Spec == Init /\ [][Next]_vars
  /\ (\A d \in Docs: WF_vars(HideTimer(d)) /\ WF_vars(Stop(d)) /\ WF_vars(Reaped(d)))
  /\ WF_vars(ReaperExit)

\* ---- safety invariants ----

TypeOK ==
  /\ \A d \in Docs: state[d] \in {"Closed", "Spawning", "Active", "Hidden", "Quarantined"}
  /\ \A d \in Docs: gen[d] \in Gens /\ timer[d] \in Ticks
  /\ \A d \in Docs: pending[d] \subseteq Ids /\ inflight[d] \subseteq Ids /\ pending[d] \subseteq inflight[d]
  /\ \A d \in Docs: started[d] \subseteq Ids /\ announces[d] \in BOOLEAN /\ registered[d] \in BOOLEAN
  /\ \A d \in Docs, id \in Ids: reqGen[d][id] \in Gens /\ deliveredGen[d][id] \in Gens \cup {-1}
  /\ \A d \in Docs: reaping[d] \in BOOLEAN /\ unreleased[d] \in BOOLEAN
  /\ \A d \in Docs, id \in Ids: sendCount[d][id] \in 0..2 /\ errorCount[d][id] \in 0..2
  /\ reaper \in BOOLEAN

Sent(d) == {id \in Ids: sendCount[d][id] >= 1}
Errored(d) == {id \in Ids: errorCount[d][id] >= 1}

\* A waiter only exists for a request that was sent.
PendingWasSent == \A d \in Docs: \A id \in pending[d]: sendCount[d][id] = 1

\* A request id is sent at most once per document: nothing is ever replayed.
NoReplayWithoutRelease == \A d \in Docs, id \in Ids: sendCount[d][id] <= 1

\* A reply is only delivered for the generation its request was issued under.
StaleNeverDelivered == \A d \in Docs, id \in Ids: deliveredGen[d][id] # -1 => deliveredGen[d][id] = reqGen[d][id]

\* A faulted key leaves Quarantined only through ReleaseQuarantine.
QuarantineIsSticky == \A d \in Docs: unreleased[d] => state[d] = "Quarantined"

\* Every waiter is settled exactly once (one reply or one structured error).
SettledOnce == \A d \in Docs, id \in Ids: (IF deliveredGen[d][id] # -1 THEN 1 ELSE 0) + errorCount[d][id] <= 1

\* The timer thread exists whenever a process is running or a close/kill is pending.
ReaperOnlyWhenActive == \A d \in Docs: (state[d] \in Running \/ reaping[d]) => reaper

\* A document without a process has no waiters, no in-flight replies and no timer.
OneProcessPerDocument == \A d \in Docs: state[d] \notin Live => pending[d] = {} /\ inflight[d] = {} /\ timer[d] = 0

\* Only Hidden documents tick, never past HiddenLimit.
HiddenTimerBounded == \A d \in Docs: (state[d] # "Hidden" => timer[d] = 0) /\ timer[d] <= HiddenLimit

\* Only a request on the wire can have been announced as started.
StartedInflight == \A d \in Docs: started[d] \subseteq inflight[d]

\* A deadline only fires for a job the service has started (or a service that never
\* announces, whose jobs count as started at the write): queue time is never counted.
DeadlineAfterStart == \A d \in Docs, id \in Ids: ENABLED (Timeout(d, id)) => id \in started[d]

\* BumpGen settles the old waiters on the host at once: no waiter stays pending under a
\* superseded generation waiting for the service to answer a cancel.
NoStaleWaiter == \A d \in Docs, id \in Ids: id \in pending[d] => reqGen[d][id] = gen[d]

\* Quarantined and its flag coincide: the flag is set by fault() alone and cleared by
\* release_quarantine alone.
QuarantineIsFlagged == \A d \in Docs: (state[d] = "Quarantined") <=> unreleased[d]

\* Only a service whose threads started (it ran) is ever quarantined: a host-side spawn
\* failure takes the service back and leaves the key free.
QuarantineOnlyAfterRegister == \A d \in Docs: unreleased[d] => registered[d]

\* ---- liveness ----

\* A hidden tab is stopped (or shown again) within HiddenLimit ticks.
HiddenEventuallyStopped == \A d \in Docs: [](state[d] = "Hidden" => <>(state[d] # "Hidden"))

\* With nothing running and nothing to reap, the timer thread eventually exits (0 threads at idle).
ReaperEventuallyExits == []( [](\A d \in Docs: state[d] \notin Running /\ ~reaping[d]) => <> ~reaper )

=============================================================================
