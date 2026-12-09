# Architecture Decision Records

This log captures the significant architecture and security decisions taken while
building the project, with the context that motivated each one. Records are
append-only: a decision is never edited away, only superseded by a later record.

Each entry states the **context** (the forces at play), the **decision** taken,
and its **status**. The intent is that a reviewer can reconstruct *why* the system
looks the way it does, not merely *what* it contains.

| # | Decision | Status |
|---|----------|--------|
| 0001 | Artifact language | Accepted |
| 0002 | Backend framework | Accepted |
| 0003 | Managed database | Accepted |
| 0004 | Image strategy | Accepted |
| 0005 | Terraform backend | Accepted (amended) |
| 0006 | Local knowledge base exclusion | Accepted |
| 0007 | Line-ending normalization | Accepted |
| 0008 | MongoDB asynchronous driver | Accepted |
| 0009 | Python language baseline | Accepted |
| 0010 | Frontend stack | Accepted |
| 0011 | Instance access and secret delivery | Accepted |
| 0012 | CI/CD platform and pipeline topology | Accepted |
| 0013 | Container registry and release model | Accepted (amended) |
| 0014 | GitHub Actions pinning strategy | Superseded by SHA pinning |
| 0015 | Deploy verification strategy | Accepted (amended twice) |
| 0016 | Observability stack and topology | Accepted |
| 0017 | Distributed tracing | Accepted (amended) |
| 0018 | Retry jitter and graceful termination | Accepted |
| 0019 | Request rate limiting at the reverse proxy | Accepted |
| 0020 | API contract as a versioned artifact | Accepted |
| 0021 | Document data model | Accepted (amended) |
| 0022 | Event-driven integration through a transactional outbox | Accepted |
| 0023 | Message broker | Accepted |
| 0024 | Idempotent consumer and settlement policy | Accepted |
| 0025 | Database per service | Accepted |
| 0026 | Event contract as a checked artifact | Accepted |
| 0027 | Trace context across the asynchronous boundary | Accepted |
| 0028 | Broker outage as a verified failure mode | Accepted |
| 0029 | Dead letters captured by the broker | Accepted |
| 0030 | Service level objectives and burn-rate alerting | Accepted |
| 0031 | Bounded writes during a database outage | Accepted |
| 0032 | Admission policies enforced by the API server | Accepted |
| 0033 | Availability measured from outside the service | Accepted |
| 0034 | AWS API emulator for infrastructure delivery | Accepted (amended) |
| 0035 | CI identity through OIDC federation | Accepted (amended) |
| 0036 | Pull request plans against the base commit | Accepted |
| 0037 | Apply on merge as the CI apply role | Accepted |
| 0038 | Kubernetes platform managed by Terraform on kind | Accepted (amended) |
| 0039 | Drift detection proven daily | Accepted |

---

## ADR-0001 — Artifact language

**Context.** The project targets US corporate standards and international
reviewers.

**Decision.** All repository artifacts — code, configuration, comments, variables,
logs, resource names, and documentation — are authored in technical English.

**Status.** Accepted.

## ADR-0002 — Backend framework

**Context.** The service requires asynchronous I/O, strict input validation, and
first-class typing.

**Decision.** FastAPI with Pydantic v2.

**Status.** Accepted.

## ADR-0003 — Managed database

**Context.** Persistence must be zero-cost, multi-node, and cloud-hosted.

**Decision.** MongoDB Atlas M0 free-tier replica set with TLS-only connections.

**Status.** Accepted.

## ADR-0004 — Image strategy

**Context.** The runtime images should minimize both attack surface and size.

**Decision.** Multi-stage builds targeting distroless (backend) and alpine
(frontend) runtime images, running as a non-root user.

**Consequences.** No shell or package manager ships in the backend runtime,
reducing exploitability; the build tooling never reaches the final image. The
frontend uses the unprivileged nginx variant listening on port 8080, so neither
runtime needs a Linux capability and both run with a read-only root filesystem
on Kubernetes.

**Status.** Accepted.

## ADR-0005 — Terraform backend

**Context.** State integrity matters, and the project should be ready for team
collaboration later.

**Decision.** Use a local backend during development, structured for migration to
a remote S3 backend with state locking.

**Status.** Accepted (amended 2026-12-05). The application stack now uses the S3
backend, configured partially so a `.tfbackend` file selects the emulator used in
CI (ADR-0034) or a real account without editing the configuration. Locking uses
the backend's native lockfile, a conditional write (`If-None-Match`) of
`<key>.tflock`, generally available since Terraform 1.11, which became the
configuration's floor. A DynamoDB lock table, the original plan, was rejected: it
is one more resource and permission set to manage, and HashiCorp deprecated
DynamoDB locking once the lockfile shipped. The bucket is versioned, keeps
superseded state for 90 days, blocks public access, disables ACLs, and refuses
requests without TLS 1.2. Objects use SSE-S3 rather than a customer managed KMS
key, which would cost a monthly fee against the zero-cost ceiling; the backend's
`encrypt` flag requests SSE-S3 explicitly in any case unless a key is named.
Server access logging is not enabled: it needs a second bucket with its own
protections and delivers on a best-effort basis, while audit-grade records of
object access come from CloudTrail data events, an account-level control. Both
choices carry an inline Trivy exception with this justification, so the scanner
keeps reporting any other finding on the bucket.

A separate bootstrap stack (`terraform/bootstrap`) creates the bucket and the CI
identities (ADR-0035). It keeps a local state, because the bucket that would hold
it does not exist until it runs, and it is applied once per account by an
administrator; that state holds no secret, and every resource in it can be
recovered with an import block. In CI, the bootstrap and application stacks are
applied to the emulator on every run, and a second Terraform process is refused
while a first one holds the lock.

## ADR-0006 — Local knowledge base exclusion

**Context.** Operator working notes may reference environment-specific detail that
should not be published.

**Decision.** The engineering knowledge base and private support notes are
git-ignored and never published; decisions worth sharing are promoted to these
public records instead.

**Status.** Accepted.

## ADR-0007 — Line-ending normalization

**Context.** Cross-platform authoring (Windows host, Linux runtime) risks CRLF/LF
churn and non-executable shell scripts inside containers.

**Decision.** `.gitattributes` enforces LF for text and shell scripts, CRLF for
Windows-native scripts, and binary handling for assets.

**Status.** Accepted.

## ADR-0008 — MongoDB asynchronous driver

**Context.** Motor is deprecated with a scheduled end-of-life; the project needs a
forward-looking asynchronous driver.

**Decision.** Use the native PyMongo asynchronous client (`AsyncMongoClient`).

**Status.** Accepted.

## ADR-0009 — Python language baseline

**Context.** The local interpreter is CPython 3.10 while container runtimes target
a newer minor; the code must run on both.

**Decision.** Target `requires-python >= 3.10` and avoid 3.11-only constructs
(for example `timezone.utc` instead of `datetime.UTC`). Container images may pin a
newer minor. CI runs a 3.10/3.11/3.12 matrix to prove the range.

**Status.** Accepted.

## ADR-0010 — Frontend stack

**Context.** The client should be lightweight and optimized with a minimal
dependency and attack surface.

**Decision.** Vite with strict TypeScript, framework-free and with zero runtime
dependencies. A same-origin reverse-proxy topology embeds no backend host in the
shipped assets.

**Consequences.** The production bundle stays a few kilobytes gzipped and issues
only same-origin requests.

**Status.** Accepted.

## ADR-0011 — Instance access and secret delivery

**Context.** SSH bastions and an inbound port 22 widen the attack surface, and
runtime secrets must not reside in images or in state that reaches version
control.

**Decision.** Manage instances through SSM Session Manager (no inbound SSH by
default) and deliver the MongoDB connection string from an encrypted SSM
SecureString parameter, read via a least-privilege instance role.

**Status.** Accepted.

## ADR-0012 — CI/CD platform and pipeline topology

**Context.** The project requires an automated, auditable quality and delivery
pipeline at zero cost.

**Decision.** GitHub Actions expressed as a directed acyclic graph: parallel
quality gates (backend matrix, frontend, Terraform validate, Kustomize +
kubeconform) fan out, then image build and scan, then an ephemeral deployment
verified by an end-to-end smoke test.
Security findings are emitted as SARIF to code scanning. The default token
permission is `contents: read`, elevated per job; concurrency cancels superseded
runs.

**Status.** Accepted.

## ADR-0013 — Container registry and release model

**Context.** Images must be published and versioned without paid infrastructure or
long-lived credentials.

**Decision.** Publish to the GitHub Container Registry on `vX.Y.Z` tags using the
ephemeral `GITHUB_TOKEN`; derive semantic tags with `docker/metadata-action`; and
attach SLSA build provenance and an SBOM. CI builds and scans images but does not
push them; only a tagged release publishes.

**Status.** Accepted (amended 2026-10-28). The services expose their version at
runtime, and before `v1.0.2` they reported `0.1.0` in every release. The
release workflow now refuses to publish a component whose declared version
differs from the tag, and the release notes reference the bare semantic image
tags (`1.0.2`), which is what the registry holds; earlier notes pointed to
`v`-prefixed tags that were never published.

## ADR-0014 — GitHub Actions pinning strategy

**Context.** Supply-chain integrity must be balanced against the maintainability
of action references.

**Decision.** Initially, pin third-party actions to major-version tags and
delegate currency to Dependabot.

**Status.** Superseded (2026-08-31). All action references are now pinned to
immutable commit SHAs, with the version retained as a trailing comment; Dependabot
continues to track and refresh the pins. The SHA pins the action's code, which a
mutable tag cannot guarantee.

## ADR-0015 — Deploy verification strategy

**Context.** A deployment gate should prove that the manifests and images actually
run together, not only that they pass admission, while creating no cloud
resources.

**Decision.** Stand up an ephemeral Kubernetes cluster (kind) on the CI runner and
load the images built in the same job. The dev overlay is first validated with a
server-side dry run, then applied for real; every rollout must complete, and an
end-to-end smoke test drives readiness and an item create/read/delete cycle
through the frontend origin, exercising the reverse proxy, the backend, and the
database together. On failure, pod state, events, and logs are captured as job
annotations. The cluster exists only for the job, so no provider resource is
created.

**Status.** Accepted (amended 2026-10-28). The original decision stopped at the
server-side dry run, with the namespace created first because a dry run does not
persist it. The first real deployment surfaced two defects that admission alone
could not detect: nginx exiting under its dropped capability set, and a database
readiness probe exceeding its timeout.

Amended again with the event pipeline (ADR-0022): the deployment also runs the
broker, the outbox relay, the audit service, and a trace collector. After the
smoke test, which reads the item's history back through the audit service, the
job asserts that the outbox holds exactly the two expected events, all
published; that the stream holds exactly those two messages; that the audit
consumer has acknowledged both; and that each event produced one trace linking
the originating request, the publish, and the consumption (ADR-0027).

## ADR-0016 — Observability stack and topology

**Context.** Metrics must be collected and visualized at zero cost without adding
an exporter sidecar or a hosted backend.

**Decision.** Scrape the backend's existing `/metrics` with Prometheus (in-process
rule evaluation, no Alertmanager locally) and visualize with Grafana, both
provisioned as code (a datasource with a fixed uid and file-based dashboards). The
plane runs behind a Compose profile so the default stack stays lean. In-cluster,
Prometheus discovers targets through pod annotations. Grafana uses anonymous
access with the login form disabled in local and in-cluster contexts to avoid
provisioning a credential; this posture is not intended for public exposure.

**Status.** Accepted.

## ADR-0017 — Distributed tracing

**Context.** Metrics and structured logs are in place, but request-level causality
across the service and its database is not observable. Adding tracing must not
bloat the minimal default image or its attack surface (ADR-0004, ADR-0010).

**Decision.** Instrument FastAPI and PyMongo with OpenTelemetry and export spans
over OTLP (HTTP). Tracing is opt-in through `OTEL_ENABLED` (off by default), so
the default build produces no spans and the dependency is inert unless enabled.

**Consequences.** A modest dependency addition is accepted to complete the three
observability signals; a bundled Jaeger instance in the Compose observability
profile makes the traces inspectable locally.

**Status.** Accepted (amended 2026-10-28). The bundled collector moved from the
retired Jaeger v1 all-in-one image to Jaeger v2, pinned by digest, which also
serves the Kubernetes dev overlay. Tracing now spans process boundaries
(ADR-0027).

## ADR-0018 — Retry jitter and graceful termination

**Context.** Replicas restarted together, as in a rollout or after a node failure,
retried the database on an identical exponential schedule and reached it as
synchronized bursts. Separately, Kubernetes removes a terminating pod from its
endpoints at the same moment it sends SIGTERM, while kube-proxy and ingress
controllers observe the removal with a delay, so a pod that stops immediately
can drop requests still being routed to it.

**Decision.** Startup retries keep the capped exponential ceiling but sleep for a
uniformly random duration up to it (full jitter). Each workload pauses in a
`preStop` hook before shutdown so routing converges first; the backend uses the
native `sleep` action because its distroless image has no shell. uvicorn drains
in-flight requests for at most 20 seconds, inside a 30-second termination grace
period, so the lifespan teardown that closes the MongoDB client always runs.
nginx stops on SIGQUIT, its graceful mode, as declared by the image.

**Consequences.** A forced kill is no longer the normal termination path. The
retry schedule becomes non-deterministic, so tests pin the random draw.

**Status.** Accepted (2026-10-28).

## ADR-0019 — Request rate limiting at the reverse proxy

**Context.** The API had no protection against a single client exhausting the
backend. The usual place for that control is the ingress layer, but expressing it
as controller-specific annotations ties it to one controller, and the widely used
ingress-nginx controller has been retired upstream.

**Decision.** Enforce a per-client limit (20 requests per second, burst of 40,
rejected immediately) in the frontend nginx, the reverse proxy that already
fronts every API call. The same control then applies under Compose, on the VM
host, and on Kubernetes. Rejections return HTTP 429 with `Retry-After` and the
backend's error envelope; health probes are exempt. The CI smoke test asserts
that a concurrent burst is throttled.

**Consequences.** Clients are keyed by connection address, so behind another
proxy the key is that proxy hop and the limit caps aggregate load per hop rather
than per end user. Per-user limits belong at the external edge (a gateway or
WAF), which can see the original client address.

**Status.** Accepted (2026-10-28).

## ADR-0020 — API contract as a versioned artifact

**Context.** FastAPI generates the OpenAPI document at runtime, and production
disables its endpoint to reduce the exposed surface. Reviewers and client
authors therefore had no stable, reviewable contract, and API changes were
invisible in diffs.

**Decision.** Commit the generated document as `docs/api/openapi.json`, produced
from the application itself by `scripts/export_openapi.py`. CI regenerates it and
fails when it differs from the committed copy, so every change to the API surface
arrives with a visible contract diff.

**Consequences.** Because CI installs the newest dependency versions within the
declared ranges, a framework release that changes schema generation can fail the
check without a code change; the remedy is to regenerate and commit, which keeps
the published contract accurate.

**Status.** Accepted (2026-10-28).

## ADR-0021 — Document data model

**Context.** The domain is a catalogue of items, each a self-contained record
with a variable-length list of tags, read and written as a whole. Persistence must
be managed, replicated, and free (ADR-0003).

**Decision.** Store each item as a single MongoDB document, with tags embedded as
an array, rather than normalizing them into relational tables. Every read
resolves without a join, writes are single-document and therefore atomic without
multi-document transactions, and the schema can evolve without migrations, with
validation enforced at the API boundary by Pydantic.

**Consequences.** Atlas M0 provides a managed, replicated deployment at no cost,
satisfying ADR-0003. The domain is simple enough that a relational design would
also serve, and free managed relational tiers exist; the choice rests on
aggregate-shaped access, schema flexibility, and native asynchronous driver
support (ADR-0008), not on a claim that relational storage could not. Queries
that span items, such as reporting, would be served by the aggregation pipeline.

**Status.** Accepted (amended 2026-10-28). The original text held that writes
need no multi-document transactions. That remains true of the item itself, but
each write now also records an event in the outbox collection, and the two
writes commit in one transaction (ADR-0022). Transactions require a replica set:
Atlas clusters, including M0, are replica sets, and the local and in-cluster
development servers run as single-member replica sets for the same reason.

## ADR-0022 — Event-driven integration through a transactional outbox

**Context.** A second service needs to react to every item change. A
synchronous call from the items API would couple its availability and latency
to that service. Publishing to a broker directly from the request handler is a
dual write: a crash, or a broker outage, between the database commit and the
publish loses the event, and publishing first can announce a change that is
then rolled back. Deriving events from MongoDB change streams avoids the dual
write but makes the published contract follow the storage schema rather than a
deliberate domain decision.

**Decision.** Each create, update, and delete writes the state change and a
CloudEvents 1.0 event to an `outbox` collection in one MongoDB transaction. A
separate relay process, built from the same image, publishes pending events to
the broker oldest first, stops a batch at the first failure so events for an
item never overtake each other, and marks each event published only after the
broker acknowledges it. Events carry the full item state, so consumers need no
callback. Published events expire after seven days through a TTL index;
unpublished events never expire.

**Consequences.** A change is never persisted without its event, and no event
describes a change that did not commit. Delivery is at-least-once, because a
crash after publishing and before marking republishes the event; the broker's
duplicate window and idempotent consumers (ADR-0024) absorb this. Consumers see
changes after a short delay, so the history is eventually consistent. The relay
runs as a single replica with a heartbeat-file liveness probe; a second replica
would stay correct but only publish duplicates. Its backlog age is exported as
a metric and alerted on.

**Status.** Accepted (2026-10-28).

## ADR-0023 — Message broker

**Context.** The outbox needs a broker that persists messages, deduplicates
republished events, supports durable consumers with explicit acknowledgement,
and allows replay. It must run at no cost on free-tier compute (a 1 GiB
instance under ADR-0011) next to the rest of the stack, and in an ephemeral CI
cluster.

**Decision.** Use NATS with JetStream: one stream (`ITEMS`) over the subjects
`items.>`, file storage, limits-based retention with a seven-day maximum age,
and a 120-second duplicate window keyed by the `Nats-Msg-Id` header, which
carries the event id. The server is a single static binary started with explicit
flags, pinned by digest, and runs non-root with a read-only root filesystem.

**Consequences.** The broker fits the memory budget with room to spare; Apache
Kafka was not chosen because its broker processes need far more memory than the
budget allows, and its strengths (partitioned throughput, a large connector
ecosystem) are not needs of this system. RabbitMQ would also fit, but
JetStream provides publish deduplication, durable pull consumers, and replay
from one component. The stream runs one replica; a production deployment would
run a three-node cluster with stream replication, a configuration change rather
than a design change. The event contract (ADR-0026) does not depend on the
broker, so it could be replaced without changing producers' or consumers'
payloads.

**Status.** Accepted (2026-10-28).

## ADR-0024 — Idempotent consumer and settlement policy

**Context.** At-least-once delivery (ADR-0022) means a consumer can receive an
event more than once: after a relay crash, after a redelivery, or when two
replicas race. A consumer that cannot tell success from a duplicate, or a
transient failure from a permanent one, either corrupts its data or retries a
poison message forever.

**Decision.** The audit service writes each event under its event id as the
document key, so a repeated event fails the uniqueness check and is
acknowledged as a duplicate. Every message is settled explicitly: acknowledged
when recorded or already recorded; terminated when malformed, because it would
fail identically on every delivery; and negatively acknowledged with a delay of
1, 2, 4, 8 … seconds (capped at 30) when the database rejects the write, for at
most five deliveries. Replicas share one durable pull consumer, so each message
is processed by one replica at a time, and the history is ordered by event time
rather than arrival order.

**Consequences.** Processing is effectively once while delivery stays
at-least-once. A storage outage longer than the retry budget drops events from
the history; this is reported by a metric and an alert rather than blocking the
stream, and the stream's seven-day retention allows those events to be replayed
by resetting the consumer. Rejected events signal a contract mismatch and also
alert.

**Status.** Accepted (2026-10-28). Amended 2026-10-30: abandoned and rejected
events become dead letters that are replayed individually (ADR-0029); resetting
the consumer is no longer the recovery path.

## ADR-0025 — Database per service

**Context.** The audit service could read the items collection directly, or
share the items database. Either would couple the two services' schemas,
releases, and failure modes, and let one service's credential reach the other's
data.

**Decision.** The audit service owns an `audit` database, reached through its
own connection string in its own Secret (`audit-mongodb-credentials`), so it
can be granted access to that database only. It never reads the items data and
never calls the items API; its state is built entirely from events. Its
readiness depends on its database alone, so the history API stays available
while the broker is unreachable.

**Consequences.** Each service can change its storage independently, and a
compromised credential exposes one database. The audit service holds a copy of
item state as of each event, which is the intended content of a history. On the
free tier both databases share one M0 cluster; isolation is by database and
credential, not by hardware. Locally and in the dev overlay both connection
strings point at the same credential-free server.

**Status.** Accepted (2026-10-28).

## ADR-0026 — Event contract as a checked artifact

**Context.** The REST contract is generated from code and checked for drift
(ADR-0020). The events have no equivalent generator, so a hand-written contract
would drift silently as the producer evolves, and consumers would discover
changes only when their validation failed in production.

**Decision.** Describe the events in AsyncAPI 3.0 as
`docs/api/asyncapi.yaml`: the server, one channel per event type, the
publishing and consuming operations, the CloudEvents envelope, the headers
including the trace context, and the item state. Backend tests hold the
document to the producer: every event type must have a channel on the subject
the relay uses, and the envelope, headers, and item state the relay actually
publishes must match the declared schemas field for field. Consumers validate
only what they rely on and ignore the rest, so adding an attribute is a
compatible change.

**Consequences.** A change to the published events fails CI until the contract
changes with it, so every event change arrives with a reviewable contract diff.
The tests check structure and constants, not full JSON Schema validation, which
keeps the test dependencies to a YAML parser.

**Status.** Accepted (2026-10-28).

## ADR-0027 — Trace context across the asynchronous boundary

**Context.** With an outbox between them, the request that changes an item and
the processing of the resulting event happen in different processes and at
different times. Without propagation, each appears as an unrelated trace, and
the delay between a change and its consumption cannot be attributed.

**Decision.** The W3C `traceparent` of the active request is stored in the
outbox document with the event. The relay starts a producer span as a child of
that stored context and sends its own context in the message headers; the
consumer starts its processing span as a child of the header context. One trace
therefore links the request, the publish, and the consumption. The relay's
polling reads are excluded from tracing, because they repeat every interval and
have no causal link to any request. Tracing stays off in the base manifests; the
dev overlay runs a collector and enables it, and the CI deployment asserts that
each event's trace contains the request, publish, and consumer spans in
parent-child order.

**Consequences.** The trace context leaves the CloudEvents payload, which
carries domain data only, and travels as a header. With tracing disabled the
stored context is forwarded unchanged, so enabling tracing on one service later
still joins existing chains.

**Status.** Accepted (2026-10-28).

## ADR-0028 — Broker outage as a verified failure mode

**Context.** The outbox (ADR-0022) and the idempotent consumer (ADR-0024)
promise that a broker outage delays events but never loses or duplicates them,
and the event-pipeline alerts promise to report such an outage. Every check so
far exercised the healthy path only, so those promises were stated, not shown.

**Decision.** Treat a broker outage as a failure mode that is injected and
verified. The CI deployment removes the NATS StatefulSet while the API takes
writes and asserts that every write still succeeds, that the events wait in the
outbox, and that the audit consumer reports itself unbound; after the broker
returns, the outbox must drain and the outbox, the stream, and the audit history
must hold the same number of events with nothing pending or awaiting
acknowledgement. The alert rules carry `promtool` unit tests that replay an
outage and its recovery.

**Consequences.** A live four-minute outage under traffic, run before this
decision, confirmed the guarantees: 327 events waited in the outbox, the backlog
drained 20 seconds after the broker returned, and 440 new events ended in the
outbox, the stream, and the audit history alike; the broker also discarded one
republished event by its message id. The same run exposed two defects that
healthy-path checks could not: the consumer reported itself bound throughout
the outage, because a reconnecting client raises nothing and its fetches only
time out, so its binding state now follows the client's connection events; and
`OutboxPublishFailing`, with a five-minute window and hold, fired only after
recovery and lingered five minutes, so it now uses a one-minute window and a
two-minute hold.

**Status.** Accepted (2026-10-29).

## ADR-0029 — Dead letters captured by the broker

**Context.** The audit consumer gives up on an event after five deliveries
(ADR-0024). Until now the only trace of an abandoned event was a log line: the
history silently lacked it, no metric counted it, and recovering it meant
resetting the consumer and reprocessing the whole stream. The outbox guarantees
that no event is lost before the broker (ADR-0022); without dead letters, the
last hop could still lose one.

**Decision.** A stream owned by the audit service, `AUDIT_DEAD_LETTERS`, captures
the advisories JetStream publishes when this consumer exhausts a message's
deliveries or terminates it. The broker records the failure, so it is captured
whatever caused it: storage errors, repeated crashes, or processing that outlasts
the acknowledgement wait; code on the failure path is not trusted to report its
own failure. The service declares the stream before binding the consumer and
exports the number of unresolved dead letters (`audit_dead_letters`), which
alerts at one. An operator command in the service image,
`python3 -m app.replay`, reads each dead letter's event back from the item
stream, records it directly in the history with the original trace context, and
removes the dead letter; `--dry-run` reports without changing anything and
`--discard-unrecoverable` removes dead letters whose event is malformed or has
aged out. The command exits non-zero while dead letters remain.

**Consequences.** An event refused by the audit database is held, counted,
alerted on, and recoverable one by one, and its trace shows the request, the
publish, every failed delivery, and the replay. Replaying into the store rather
than republishing keeps the item stream an exact record of what was published
and leaves other consumers unaffected; recording is idempotent, so a replay
that races the live consumer or runs twice records each event once. An advisory
points to the event by stream sequence and does not carry it, so a dead letter
is recoverable only while the item stream retains the event (seven days). The
replay is a command rather than an HTTP endpoint because the service's HTTP
surface, reachable through the public proxy, is read-only. CI refuses one
event's write with a collection validator, asserts it becomes a dead letter and
stays out of the history, then replays it and asserts the history holds it and
nothing remains pending.

**Status.** Accepted (2026-10-30).

## ADR-0030 — Service level objectives and burn-rate alerting

**Context.** The API alerted on fixed thresholds: more than 5% server errors, or
a p95 above 500ms, sustained for five minutes. Such rules say nothing about how
much unreliability is acceptable, page on brief spikes that cost little, and
stay silent on a modest error rate sustained for days, which costs a great deal.
They also counted probe traffic alongside client requests.

**Decision.** The items API has two objectives over a rolling 30-day period,
measured on its versioned `/api/` routes only: 99.5% of requests answered
without a server error, and 99% completed within 500ms. Recording rules compute
each error ratio once per window, from five minutes to thirty days, and the
remaining budget. Alerts follow the multiwindow, multi-burn-rate method of the
Google SRE Workbook: a burn rate of 14.4 over one hour or 6 over six hours pages,
and 3 over one day or 1 over three days opens a ticket. Each long window is
paired with a short one, a twelfth of its length, so an alert ends soon after
the burn stops. The rules replace `HighErrorRate` and `HighRequestLatencyP95`
and carry `promtool` tests, including a low-traffic outage diluted by probe
traffic, a page that clears after the burn stops, and a day-long modest error
rate that opens a ticket without paging; each test fails when its property is
removed from the rules. Local Prometheus retains 31 days so the 30-day windows
are complete. A Service Level Objectives dashboard shows the indicators, the
budgets, and the burn rates against the alerting thresholds. Generating the
rules with a tool such as Sloth or Pyrra was considered; with two objectives,
hand-written rules under unit tests add no dependency and stay readable.

**Consequences.** Alerts now express budget consumption: a short spike that
spends little of the budget no longer pages, and a slow leak opens a ticket. In
a live five-minute database outage under five requests per second, both fast
burn alerts fired 3 minutes 50 seconds after the outage began: about 30 seconds
until the first failed response, up to a minute for the once-a-minute recording,
and the time for the one-hour ratio to cross 14.4 times the budget. The
indicator is measured at the service, so a request that never reaches it is not
counted: in Kubernetes, readiness withdraws the pods while the database is down
and the proxy answers instead; ADR-0033 closes this gap with synthetic probes. The
in-cluster Prometheus
keeps one day, so its 30-day windows cover that day only. Over a short local
history an incident dominates the 30-day ratios; the same outage within a month
of steady traffic would spend about 2% of the availability budget.

**Status.** Accepted (2026-10-30).

## ADR-0031 — Bounded writes during a database outage

**Context.** The first live outage run for ADR-0030 showed no server errors at
all. With MongoDB stopped for 90 seconds, each write waited inside the driver's
transaction helper, which retries transient errors for up to 120 seconds. The
reverse proxy gave up after its 60-second read timeout and answered 504, while
the driver kept retrying; MongoDB returned within the retry window, the writes
committed, and the service recorded them as successful, slow requests. Clients
were told the writes failed although they had succeeded, so a retry would
create duplicates, and the availability indicator saw nothing.

**Decision.** Every write runs under a client-side operation deadline
(`pymongo.timeout`, `MONGODB_TRANSACTION_TIMEOUT_MS`, default 10 seconds), which
bounds each attempt and the transaction retries together, well inside the
proxy's timeout. A database that is unreachable or exceeds the deadline is
answered with `503 service_unavailable` and `Retry-After: 5`, documented on every
item operation in the OpenAPI contract; other driver errors remain internal
errors. CI removes the database in the deployed cluster, sends a write to a
backend pod, and asserts a 503 with `Retry-After` within 20 seconds and that the
refused write did not commit.

**Consequences.** In the live five-minute outage that followed, under open-loop
traffic, no request timed out at the proxy: 870 writes were refused within at
most 10.5 seconds and 881 reads within 6.1 seconds, all counted by the
availability indicator. A client learns of the failure while it can still act on
it. A commit whose acknowledgement is lost when the deadline expires can still
leave its outcome unknown; idempotency keys on creation would close that case.

**Status.** Accepted (2026-10-30).

## ADR-0032 — Admission policies enforced by the API server

**Context.** The workloads were hardened by convention: non-root users,
read-only root filesystems, dropped capabilities, resource bounds, probes, and
digest-pinned third-party images. Nothing enforced it, and an audit of the
rendered overlays against those rules found fourteen violations: the dev
MongoDB ran as root with a writable filesystem, a tag-only image, and no
liveness probe; Prometheus and Grafana used tag-only images; the outbox relay
had no readiness probe; and every workload mounted the default service
account's token although only Prometheus calls the Kubernetes API.

**Decision.** Enforce the rules at admission with native mechanisms only. The
`microservice` and `monitoring` namespaces carry Pod Security Admission labels
for the `restricted` profile. Five ValidatingAdmissionPolicies, written in CEL,
cover what the profile does not: read-only root filesystems, resource requests
and a memory limit, digest-pinned third-party images, liveness and readiness
probes, and no default service account token. Their bindings select the two
namespaces by the immutable name label. Kyverno and OPA Gatekeeper were
considered; both run a controller in the cluster, which costs memory on a
free-tier node and adds a component that must be available for admission to
succeed, while the API server has evaluated these policies natively since
Kubernetes 1.30. The Kyverno CLI is still used, offline, to unit-test the
policies, because it evaluates the same CEL without a cluster.

**Consequences.** The violations were fixed rather than exempted: MongoDB runs
as its image's unprivileged user with a read-only root filesystem, no
capabilities, and a liveness probe, verified first in a container with the same
restrictions; the monitoring images are pinned by digest; the relay's readiness
follows its heartbeat; and no workload mounts a token it does not use. CI runs
25 policy test cases, evaluates every workload the overlays deploy, and in the
ephemeral cluster submits the same fixtures to the API server and a pod running
as root, asserting each is admitted or refused for the expected reason. The
project's own images are exempt from digest pinning, because the pipeline that
deploys them builds them from the same commit; a production overlay would
promote them by digest. Policies apply only to the project's namespaces, so
cluster components are unaffected.

**Status.** Accepted (2026-10-30).

## ADR-0033 — Availability measured from outside the service

**Context.** The availability objective (ADR-0030) reads the backend's own
counters, so a request that never reaches the backend is not counted. While the
database is down, readiness withdraws every backend pod and the reverse proxy
answers alone: the outage clients experience leaves the indicator flat. The
proxy, nginx without a metrics module, exposes no per-status counters to read
instead.

**Decision.** A blackbox exporter sends a read through the reverse proxy every 15
seconds to the items API, the audit API, and the web client. The items API's
`probe_success` feeds a second availability objective with the same 99.5% target
and burn-rate thresholds, while the other endpoints alert directly and the prober's
own absence alerts as well, since a missing prober would otherwise silence every
edge alert. The service-side objective stays: it measures all real traffic,
including writes, where a probe samples a single read. The monitoring plane, until
now only rendered and validated, is deployed in the CI cluster, because these
probes are only proven by running them.

**Consequences.** CI removes the database and asserts the backend's 5xx counter
stands still while every probe fails, which shows the blind spot directly and the
probes seeing through it. In a live run, the backend was stopped for six minutes
after an hour of healthy traffic: the edge burn alert fired 195 seconds in and the
service-side burn alerts never did. That detection time is optimistic, because the
alert fired through its six-hour condition with only 70 minutes of history; with a
full window the 14.4x condition needs about 4.3 minutes of total outage.

Running the probes also found a defect no service-side signal could reveal: the
proxy set no timeouts, so with no backend pod ready, a client waited on a dropped
connection for nginx's 60-second default and then received a bare 504. In the live
run clients received 1,118 502s taking up to 38.5 seconds and four 504s at exactly
60. The proxy now gives up on a connection after 3 seconds and on a response after
30, above the backend's own deadlines, and answers 502 with the standard error
envelope and `Retry-After`: 3.0 seconds for a dropped connection, 8 milliseconds
for a refused one, and 30 seconds for an upstream that never answers. A repeat
outage under the same traffic produced 280 502s, none slower than 3.00 seconds, and
no 504. The status stays 502 so an operator can tell the proxy answered alone. Both alert
families fire when the backend answers with errors; without an Alertmanager locally
they are not deduplicated. A single probe has coarse resolution, four samples a
minute, and one lost probe on a stack with little history can briefly exceed the
short and long windows at once. The probes add about four reads a minute to the
service-side indicators, which also keeps them defined while the service is idle.

**Status.** Accepted (2026-10-30).

## ADR-0034 — AWS API emulator for infrastructure delivery

**Context.** The Terraform had only ever been validated: `fmt`, `validate`, and a
configuration scan. Planning, applying, locking, and drift detection need an AWS
API to talk to, and the project may not open a cloud account, register with a
hosted service, or hold a payment method (cost ceiling zero, no accounts).

**Decision.** Run Moto in server mode as the AWS API on the CI runner, from its
official image pinned by digest, unprivileged, read-only, and with every
capability dropped. It serves HTTPS with a certificate from a CA generated for
the run and trusted only through `AWS_CA_BUNDLE`, so provider downloads keep the
system roots. Terraform reaches it through `AWS_ENDPOINT_URL`: the stacks carry
no endpoint, and a real account differs only in the backend file, the
credentials, and the endpoint. The bootstrap stack has one switch,
`aws_emulator`, off by default, for the settings that cannot come from the
environment (path-style S3 addressing, and no account lookup at configure time,
because the provider would otherwise read bucket tags through S3 Control at a
host name that only resolves in AWS).

LocalStack was the first candidate and was rejected: since its 2026.03 release
the image does not start without an auth token, which requires an account, and
pinning an older image would freeze it without security fixes. A real AWS free
tier account was out of scope by constraint. Hand-written mocks were rejected
because they would test the mocks, not the provider: with an emulator, every
request is the one the official AWS provider makes.

**Consequences.** A spike on the current stack applied every resource it defines
and re-planned with no changes. What the emulator cannot show is covered
elsewhere or stated:

- It enforces IAM only by action: the Resource and Condition elements of
  identity policies are ignored, and any web identity token is accepted without
  checking the trust policy's subject and audience. Offline `terraform test`
  runs check those documents instead.
- It ignores the Condition element of bucket policies, so a conditional deny
  becomes a blanket deny; the TLS-only bucket policy is therefore not applied to
  the emulator and is verified offline.
- It drops tags sent inside `CreateBucket`, which the provider has done since
  AWS added tag-on-create. The verification reconciles exactly that difference
  and fails on any other.
- An instance is recorded but never boots, so user data never runs; running the
  workload is proven on a real Kubernetes cluster instead.

The emulator image is not tracked by Dependabot, because the reference lives in
a script rather than a Dockerfile; it is bumped by hand.

**Status.** Accepted (amended 2026-12-08). The first consequence above is wrong
about Resource. With IAM enforcement switched on (ADR-0037), the emulator
evaluates a statement's Resource against the ARN its handler supplies, which
S3 buckets and objects and IAM calls on an existing role carry; every other
call is evaluated against `*`, so an Allow scoped to a named resource does not
match and the call is denied where AWS would allow it. It also authorizes some
S3 calls under the API operation's name (`s3:ListObjectsV2`, `s3:HeadBucket`,
`s3:HeadObject`) instead of the IAM action AWS checks (`s3:ListBucket`,
`s3:GetObject`). Conditions are still not evaluated, trust policies are still
not checked when a token is exchanged, and `sts:GetCallerIdentity` is always
allowed. ADR-0037 describes how the CI roles' policies are projected onto these
semantics without weakening the policies themselves.

## ADR-0035 — CI identity through OIDC federation

**Context.** A pipeline that plans and applies infrastructure needs cloud
credentials. Long-lived access keys stored as repository secrets can leak, never
expire on their own, and identify no particular workflow. The role that applies
changes also needs enough IAM power to create the instance role, which is a
privilege escalation path if left open.

**Decision.** The bootstrap stack trusts GitHub's OIDC issuer and creates two
roles under the `/ci/` path. The plan role is trusted by pull requests and by
`main` (for drift detection); it reads infrastructure and the state and may write
nothing but `.tflock` objects. The apply role is trusted only by jobs bound to the
`production` GitHub environment. Both trust policies match the audience and the
subject exactly; a `StringLike` subject would admit any branch, tag, or fork
workflow.

The permissions were derived from the provider's own debug log (`rpc.method`)
while planning, applying, re-planning, and destroying the application stack
against the emulator, then completed with actions AWS authorizes without a
separate API call (tag-on-create, `iam:PassRole`) and with the update paths a
later change or a drift remediation takes. No action is a wildcard. IAM and SSM
access is scoped by name prefix and S3 by key; EC2 actions are bound to the
stack's region instead, since most accept no resource ARN known before the
resource exists. Tag-based conditions for EC2 were deferred because no offline
tool evaluates them and a wrong one fails only in a real account.

The apply role may create and change roles only if they carry a permissions
boundary the bootstrap stack defines (Session Manager connectivity and the
stack's own parameters), may attach only the Session Manager managed policy, and
may pass roles only to EC2. Without the boundary it could create a role with any
inline policy and pass it to an instance. The `/ci/` path keeps both CI roles out
of the namespace the apply role manages. Explicit denies keep the state bucket's
protections and history out of reach even if a broader policy is attached later.

**Consequences.** No credential is stored anywhere. Offline tests assert the
exact subjects, the absence of wildcard actions, that the plan role writes only
lock objects, and that every escalation path requires the boundary; thirteen
deliberate weakenings of the policies were each caught by them. The plan role
reads the database connection string, because refreshing the SecureString
parameter returns it; the same value is in the state the role must read, so PR
plans in a real account must never run for forks. The roles are applied to the
emulator on every CI run but have not been assumed in a real account: a first real
run would confirm the authorization-only actions, which the emulator does not
require.

**Status.** Accepted (amended 2026-12-08). The first OIDC token GitHub issued to
this repository's workflows (ADR-0037) carried the subject
`repo:Carlosmarroquin20@60626200/Automated-Cloud-Architecture-for-MongoDB-Backed-Microservices@1327175297:pull_request`.
GitHub adds the owner and repository IDs to the subject of repositories created,
renamed, or transferred after 2026-07-15, and this one was created after that
date, so the name-only subjects the trust policies matched would have refused
every token in a real account; the tests asserted the subjects as written and
could not show it. The bootstrap stack now builds the subjects from
`github_owner_id` and `github_repository_id`, which default to this
repository's IDs. A repository deleted and re-created under the same name gets
new IDs and is no longer trusted. Leaving both variables empty restores
name-only subjects for older repositories, and setting only one is rejected.
Every CI run now checks a real token's issuer, audience, subject, and expiry
against the trust policies.

## ADR-0036 — Pull request plans against the base commit

**Context.** A pull request that changes infrastructure was reviewed from its
diff alone: nobody saw what Terraform would do. A plan needs an account to plan
against, and the emulator (ADR-0034) starts empty on every run, so a plain plan
lists every resource as a create and hides the change under review. The checks
also stopped at `fmt` and `validate`: nothing linted provider-specific values,
and the configuration scan reported findings without ever blocking a merge.

**Decision.** A dedicated `Infrastructure` workflow, triggered only by changes
to the Terraform code and its scripts, owns every Terraform job. On a pull
request it:

- runs `fmt`, `validate` with the offline tests, TFLint (every core rule plus
  the AWS ruleset, pinned and signature-verified), and a blocking Trivy gate on
  HIGH and CRITICAL findings; each check runs even if an earlier one fails, so
  one run reports every problem;
- checks out the merge commit GitHub prepares, applies its first parent (the
  base branch) to the emulator, and plans the merge commit on top of that state,
  for the bootstrap stack and the application stack on the S3 backend. A stack
  the base does not have, or an application stack that did not yet use the S3
  backend, is planned from empty, and the comment says which;
- posts one comment per pull request, edited on every run: the check results,
  counts per stack, every changed address with destroys and replacements first
  and in bold, and the full plan text, truncated well below the comment limit
  with the complete plans kept as a run artifact.

The plan runs in parallel with the static checks, so a lint failure still
yields a plan to review. Rendering lives in two scripts that run the same way
locally (`make infra-plan`).

Alternatives rejected:

- Planning against an empty account: every pull request would show the whole
  stack as new.
- Carrying emulator state between runs as an artifact of the last `main` run:
  it is lost when the artifact expires, races between concurrent pull requests,
  and drifts from the code it came from. Rebuilding from the base commit is
  deterministic.
- Hosted plan services (Terraform Cloud, Spacelift, Atlantis): accounts or a
  server to run, against the constraint. A dedicated comment tool (tfcmt) adds a
  binary to verify and pin for what a short script does.
- Checkov instead of Trivy: Trivy already scans the repository and feeds code
  scanning; a second scanner adds a Python toolchain and a second exception
  syntax for the same rules.
- `pull_request_target` to comment on pull requests from forks: it runs the pull
  request's code with a write token. Forks get the plan in the job summary
  instead; a two-stage `workflow_run` design would comment on them too and is
  not justified until outside contributions exist. In a real account the same
  holds for credentials: GitHub issues no OIDC token to fork pull requests,
  which is what ADR-0035 requires.

**Consequences.** Making Trivy blocking surfaced two existing findings, both
consequences of the zero-cost network topology: unrestricted egress (no NAT
gateway or VPC endpoints to filter by destination) and a public subnet (the
instance's only route out). They carry inline exceptions with that
justification, like the two on the state bucket (ADR-0005); narrowing egress to
ports 443 and 27017 waits for a run that boots an instance, since it changes
what the instance reaches at boot. MEDIUM findings (VPC flow logs) are still
reported to code scanning without blocking. TFLint found that the three modules
declared no Terraform or provider version; each now states a minimum and leaves
exact pins to the root. The plan is only as faithful as the emulator: values
AWS would reject and IAM conditions do not fail here (ADR-0034), and the
comment names the emulator. A plan costs one extra apply of the base, a few
minutes of runner time. TFLint and its AWS ruleset are pinned in the workflow
and `.tflint.hcl`, outside Dependabot's reach, and are bumped by hand.

**Status.** Accepted (2026-12-07).

## ADR-0037 — Apply on merge as the CI apply role

**Context.** Pull requests showed a plan (ADR-0036), but nothing applied a merged
change, and the apply role (ADR-0035) had never been assumed: every apply so far
ran with the emulator's administrator credentials, and the emulator did not
enforce IAM. A permission missing from the role, or one it should not have,
would surface only in a real account. Its trust policy had been checked only
against subjects written into the tests, never against a token GitHub issued.

**Decision.** A push to `main` that touches the infrastructure runs an `apply`
job after the static checks and the state verification pass. The job is bound to
the `production` environment, which is the subject the apply role trusts, and
is serialized with a concurrency group that never cancels a run in progress, so
two merges never apply at once and an apply is never interrupted half way.
`scripts/terraform-apply.sh` then:

- applies the bootstrap stack as an administrator, as it is applied in a real
  account (ADR-0005);
- checks the job's real GitHub OIDC token against both trust policies read back
  from the emulator: issuer, expiry, and an exact match on audience and subject,
  the operators those policies use. The emulator issues credentials for any
  token (ADR-0034), so this check is where the trust is enforced; the apply job
  expects the apply role to admit its token and the plan role to refuse it;
- exchanges the token for credentials of both roles and switches the emulator to
  enforce IAM, after which the administrator credentials are refused;
- tries, as each role, calls it must not be able to make (create an IAM user,
  remove the workload boundary, suspend state versioning, delete the state
  bucket, write state outside its prefix, peer the VPC; as the plan role, create
  a VPC or overwrite the state) and requires every one to be refused, then
  requires the plan role to write and remove a lock object;
- as the apply role, applies the previous `main` on the S3 backend and the
  merged commit on top, so the update paths of the merge are exercised, requires
  a re-plan with no changes, reads back the security properties with the AWS CLI
  (IMDSv2 required, encrypted volumes, only the application port open, the
  instance role bound by the workload boundary, the connection string stored as
  a SecureString), and destroys the stack, which needs the permissions a removal
  from the code needs.

Every pull request runs the same script as a rehearsal against its base commit,
with its own token, expecting the opposite trust decisions: the plan role
admits a pull request token and the apply role refuses it. A broken permission
therefore fails the pull request, not the merge. Fork pull requests receive no
token and run the rehearsal with a placeholder.

The emulator's IAM evaluation differs from AWS (ADR-0034, amended): it matches
Resource only where its handler supplies an ARN and evaluates every other call
against `*`, and it names some S3 permissions after the API operation. The
script replaces each role's policy with a projection before enforcing: every
action and every Deny is kept, S3 statements keep their resources and gain the
operation names, and the Resource of the other Allow statements widens to `*`.
The emulator thus proves the action set and the S3 key scoping; the remaining
resource scoping and the conditions stay proven by `terraform test`
(ADR-0035). Removing a single action the stack needs (one at create, one at
update, one at destroy) was each caught by the run.

Alternatives rejected:

- Applying with the emulator's administrator credentials: it proves the code,
  not the role, which is what a real account would run as.
- Enforcing IAM against the policies as written: every resource-scoped Allow
  outside S3 would be denied by the emulator and not by AWS, so the projection
  would be replaced by a role with wildcard resources, weakening the real
  policy to satisfy the emulator.
- Using the emulator's acceptance of any token as the trust test: it accepts a
  fork's token as readily as a merge's.
- Applying only on merge, without the rehearsal: a missing permission would be
  found after the merge, with `main` already broken.
- Manual approval on the environment: a solo maintainer would approve the merge
  they just made, and the emulator holds nothing to protect; the environment is
  there for its subject.

**Consequences.** The first real token exposed a defect the offline tests could
not: the trust policies matched name-only subjects, and GitHub issues subjects
with owner and repository IDs for this repository, so every assume-role would
have failed in a real account (ADR-0035, amended). The `production` environment
is the boundary of the apply role: a workflow on any branch that names it
receives the apply subject unless the environment admits deployments from
`main` only. The environment was created with a deployment branch policy that
admits `main` and nothing else; that is a repository setting, not code in this
repository, so a fork or a copy of the repository must set it again before its
roles are used in a real account. The environment needs no secret. An apply costs about three minutes of runner time.

**Status.** Accepted (2026-12-08).

## ADR-0038 — Kubernetes platform managed by Terraform on kind

**Context.** The cluster deployments verified in CI (ADR-0015) are driven by
`kubectl`: the cluster is created by an action, the manifests applied with
`kubectl apply -k`, and nothing records what was deployed or detects that it
changed. The infrastructure track asks for the same lifecycle the AWS stacks
have, plan, apply, re-plan, destroy, for a Kubernetes platform, without a cloud
account. Autoscaling had never worked in a CI cluster: the backend's
HorizontalPodAutoscaler reads CPU from the metrics API, which kind does not
serve.

**Decision.** Two Terraform roots under `terraform/kind`, each with a local
state:

- `cluster` creates a single-node kind cluster from a node image pinned by
  digest, through the `tehcyx/kind` provider, and writes its kubeconfig;
- `platform` installs metrics-server from its Helm chart (pinned chart and
  image digest) and applies the admission policies (ADR-0032) and the `dev`
  overlay as `kubernetes_manifest` resources, from the manifests Kustomize
  renders. The policies are applied before the namespaces, the namespaces
  before their contents, and the workloads last, each waiting for its rollout,
  so the apply returns once the platform is running.

Two roots, because the Kubernetes and Helm providers need the cluster's address
when they are configured, before any resource exists; in one root the first
plan would fail. Kustomize stays the source of the manifests, so the
deployment verification (ADR-0015) and this stack deploy the same objects.
`scripts/platform-deploy.sh` loads the service images built by the job into the
node, applies both roots, requires both to re-plan with no changes, waits for
metrics-server to report the node and for the backend's autoscaler to read CPU
utilization, runs the end-to-end smoke test through the frontend, and destroys
both roots, platform first, then checks that the node is gone. It runs on every
pull request that touches the Terraform, its scripts, or the manifests.

Alternatives rejected:

- Creating the cluster with the kind CLI or action and managing only the
  platform with Terraform: the cluster would stay outside the state, and
  destroying it would be a script, not a plan.
- The `kustomization` provider: it renders the overlays itself, but it is a
  further community provider, and rendering with the same `kubectl kustomize`
  the other jobs use keeps one renderer.
- Wrapping the manifests in a Helm chart of the project: a second packaging of
  the same objects that would drift from the overlays.
- One root with the cluster and the platform: the providers cannot be configured
  against a cluster that does not exist yet; the workarounds (targeted applies,
  provider configuration from unknown values) are fragile.
- A remote backend for these roots: the cluster lives as long as the job, and
  its state would describe nothing once the runner is gone.

**Consequences.** The platform job is the first time the HorizontalPodAutoscaler
reads a metric in CI. `tehcyx/kind` is a community provider: it is pinned
exactly, and the lock file records its checksums for every platform the
project is developed on. metrics-server runs with `--kubelet-insecure-tls`,
because kind's kubelets serve self-signed certificates; the flag is confined to
this local platform. A `kubernetes_manifest` resource needs the API server
during planning, so the platform root cannot be planned offline; the static
checks validate it, and the platform job plans and applies it against the
cluster it creates. The node image, chart, and providers are bumped by hand or
by Dependabot's Terraform updates; the image digests are outside its reach.

**Status.** Accepted (amended 2026-12-09). The backend Deployment declared
`replicas: 2` while its HorizontalPodAutoscaler scales it between 2 and 5. The
re-plan right after an apply could not show the conflict, because the
autoscaler was still at its minimum; in a cluster that lives longer, every scale
would read as drift and every apply would undo it. The Deployment no longer
declares a replica count, and the platform root refuses an autoscaled workload
that declares one. Its manifests also force field-manager conflicts, without
which a plan reverting a change made with `kubectl` failed to apply (ADR-0039).

## ADR-0039 — Drift detection proven daily

**Context.** Infrastructure changes made outside Terraform, from a console
during an incident or by another tool, are invisible until a later apply
reverts them or fails on them. Detection needs a schedule, an identity that can
read everything and change nothing, and a signal precise enough that an alert
is acted on. The emulator and the kind cluster start empty on every run, so
nothing in them ever drifts by itself: a detector that never fires cannot be
told apart from one that is broken.

**Decision.** A `Drift` workflow runs every day (05:17 UTC), on demand, and on
pull requests that change the infrastructure code or the drift check. It
stands up what `main` describes, changes it outside Terraform the way an
operator would, and requires the detector to report exactly those changes:

- **AWS stack** (`scripts/terraform-drift.sh`). An administrator applies the
  bootstrap and application stacks, the state that the apply job maintains, and
  creates an IAM user standing for an operator with console access. The job's
  own OIDC token is checked against both trust policies: a scheduled run on
  `main` and a pull request must be admitted by the plan role and refused by the
  apply role, so detection runs with read-only credentials. With IAM enforced,
  the plan role must plan the untouched stack clean (a detector that reports
  drift on an untouched stack is noise). The operator then opens SSH to the
  internet on the application security group and widens the instance role's
  inline policy to every S3 action. The plan role's plan must exit 2, name
  exactly those two resources with exactly the drifted attributes (`ingress`,
  `policy`), plan an in-place update of each and nothing else, and the plan
  role must be refused when it tries to revert the drift itself. The saved plan
  is applied as the apply role, the AWS CLI must show the rule and the statement
  gone, and a new plan must be clean.
- **Kubernetes platform** (`scripts/platform-deploy.sh`, ADR-0038). A scale the
  backend's autoscaler owns must not read as drift, and a ConfigMap edited with
  `kubectl` must be planned as an update of exactly that object and restored by
  applying the plan. The backend Deployment no longer declares a replica count,
  and the platform root has a precondition that refuses an autoscaled workload
  that declares one. The platform's manifests force field-manager conflicts:
  a field changed with `kubectl` is recorded under another field manager, and
  server-side apply refused the plan that reverted it until Terraform was
  allowed to take its own fields back. Fields a controller owns are not
  declared, so forcing never reaches them.

The signal is what a plan must change back. Terraform's `resource_drift` also
lists refresh differences that change nothing; on the first run it reported
four more resources than were changed (tags read back as `{}` instead of
`null`, a computed block on the instance, the role's read-only view of the
inline policy managed by its own resource), and alerting on those would turn
every run into an alert. The report keeps the drifted resources that have a
planned change, with their drifted attribute names, and appends Terraform's own
rendering of the plan, which masks sensitive values; values never enter the
report otherwise.

Alternatives rejected:

- `terraform plan -refresh-only` as the detector: it reports the same refresh
  noise and nothing about what reconciling would change.
- driftctl: in maintenance mode since 2023, and it compares against a cloud
  inventory the emulator cannot fully provide.
- Hosted drift detection (Terraform Cloud, Spacelift): accounts, against the
  constraint.
- Reconciling automatically when drift is found: a change made during an
  incident may be the fix, and reverting it unattended could undo it. In this
  workflow the reconciliation proves that the apply role can revert drift; in a
  real account it is a decision, taken by re-running the apply from `main` or by
  codifying the change.
- Opening an issue on every detection: the injected drift is detected on every
  run by design, so an issue would open daily. A failed run is the signal, and
  GitHub notifies it; an issue becomes useful once a real account replaces the
  injection.
- Keeping the replica count and marking it computed in Terraform: the other
  deployment path (`kubectl apply -k` in the CI deployment) would still reset
  it, and Kubernetes recommends removing the field when an autoscaler manages
  the workload.

**Consequences.** Two defects of the Kubernetes platform (ADR-0038) surfaced
only because drift was exercised: the replica count fought the autoscaler, and
drift made with `kubectl` could be detected but not reverted. The plan role's
`ref:refs/heads/main` subject, so far only asserted by the offline tests, is
exercised daily with a token GitHub issues.
Detecting drift took the plan role through a full plan under enforced IAM for
the first time. The reconciliation applies a plan made by another identity,
the reviewed one, so what is applied is what was reported. Removing the
apply role's `ec2:RevokeSecurityGroupIngress`, or granting it to the plan role,
fails the run. The report names attributes at the top level (`ingress`, not
which rule); the rendered plan shows the rule. The autoscaler check races the
autoscaler, which scales back to its minimum within seconds; it counts only
when the scaled value survives the plan and retries up to three times. GitHub
disables scheduled workflows in a public repository after 60 days without
activity, and notifies the user who last changed the schedule when a scheduled
run fails. Against a real
account the workflow keeps the plan and the report and drops the injection and
the reconciliation: exit code 2 from the plan role is the alert.

**Status.** Accepted (2026-12-09).
