# 0014. Real-path differential and golden-master behavioral testing

Date: 2026-11-25
Status: Accepted

## Context

The REST API deliberately adapts, and in some cases corrects, legacy
`Sauron::BackEnd` behavior in `SauronAPI::Repository` (ADRs 0001, 0009, and
0011). Existing controller-parity suites lock down HTTP contracts, while
legacy TAP suites cover shared functions. Neither executes the same operation
through both the actual Apache CGI path and the real Mojolicious HTTP service
and then compares domain DB state plus generated BIND output.

Legacy-vs-REST comparison in one revision also cannot detect a shared
`BackEnd` or generator change that alters both paths identically.

## Decision

Implement an isolated Docker Compose test environment whose Perl harness
executes the actual Apache/mod_cgi application and the actual REST API against
independent, freshly restored databases. It compares:

- Semantic operation outcomes rather than transport-specific HTML/JSON;
- Structured PostgreSQL state across domain tables;
- Ordered `named.conf` directives, per-zone resource records with TTLs, SOA
  fields, generated file lists, and `named-checkconf` / `named-checkzone`
  results.

Three complementary modes use the same scenario definitions:

- Differential Legacy CGI vs. REST API;
- Checked-in golden masters independently for the legacy and REST paths;
- Cross-revision bundles captured from separately built application images.

Golden snapshots are checked into `tests/behavioral/expected/` and regenerated
only by the explicit `update-golden.sh` approval workflow. They are the normal
shared-logic regression check. Cross-revision checking runs on pull requests
or manually, avoiding two application builds on every push.

ADR-backed intentional deviations are narrowly matched in
`SauronBehavioral::Deviations`. Newly found, unapproved inconsistencies are
reported separately as `KNOWN_INCONSISTENCY` (TAP TODO by default), never
silently treated as approved or equivalent.

## Alternatives considered

**Only existing controller-parity TAP tests.** Rejected as the complete
solution: they can exercise the same implementation as changed code and do
not use Legacy CGI as the execution reference.

**Only cross-revision comparison on every push.** Rejected for the default
workflow: it doubles builds, checkouts, and scenario execution. Golden files
provide faster long-term regression detection; exact-reference comparison is
retained for PR/manual high-confidence review.

**Simple text `pg_dump`/`diff` of BIND files.** Rejected: timestamps, random
temp paths, and row/order presentation make maintenance fragile. Structured
row comparison and TTL-preserving zone parsing distinguish semantic behavior
from irrelevant formatting. `named.conf` ordering is preserved because ACL
order affects BIND semantics.

**Golden-only differential comparison or treating legacy data as truth.**
Rejected: Legacy CGI is the compatibility reference, not absolute correctness.
Golden masters characterize current behavior and require review to change.
Unapproved legacy/API differences are explicitly surfaced, not normalized.

## Consequences

- The test stack is fully disposable, uses synthetic data and credentials,
  does not expose host ports, and uses no production services.
- Production code is unchanged. The stacked image builds and installs from
  source instead of mounting the developer checkout.
- An adapter is required for each operation. This maintenance cost buys real
  CGI validation (`form_check_form`, menu handlers) plus API validation,
  instead of a shared-function approximation.
- Legacy and API session tables are excluded from the domain comparison;
  audit `history` is included. Every exclusion is documented with a reason.
- Golden review becomes a required part of approving intentional behavior
  changes. New unapproved inconsistencies can be checked with
  `BEHAVIORAL_STRICT_KNOWN=1`.
- `.github/workflows/behavioral-regression.yml` produces TAP, JSON, JUnit,
  text reports, and both app/Postgres logs as artifacts. Mandatory branch
  protection can be enabled only after successful runs are observed.
- The initial suite covers high-risk DNS mutation sequences and documented
  VLAN/ACL deviation paths. It is not exhaustive; DHCP/KEA, server CRUD,
  groups/templates, users, approval workflows, and read-side list/search
  equivalence need separate coverage before any broad parity claim.
