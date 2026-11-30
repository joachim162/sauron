# Research and implementation: automated behavioral regression testing

Status: Initial implementation, 2026-11-25  
Branch: `feature/behavioral-regression-testing`  
Base: `modernize/rest-api` at `0b9fa460705b928771e5b24600c1647975e8233a`

## Executive summary — PARTIAL GO

Differential testing against the **actual legacy Apache CGI application**, plus
checked-in golden masters and exact-revision comparison, is technically suitable
for Sauron. The project already provides every difficult piece: a containerizable
CGI runtime, a running Mojolicious application with password authentication,
PostgreSQL schema SQL, a synchronous generator, `named-checkconf`, and
`named-checkzone`.

The implementation detected both kinds of deliberately injected regression:

1. A Repository-specific host TTL error disappeared under neither execution
   path; the report identified the DB field and both A/PTR TTL differences.
2. A shared `Sauron::BackEnd::add_net` field-value error changed both execution
   paths identically. Golden masters and independent revision bundles detected
   it; legacy-vs-REST comparison correctly did not invent a path difference.

**PARTIAL**, rather than unqualified GO, because the initial 14 scenarios only
cover selected DNS/network workflows and there is no claimed coverage of every
resource, list/search/permissions behavior, DHCP/KEA generator, approvals, or
running-name-server behavior. The harness also found real pre-existing
inconsistencies. These remain unapproved findings, not evidence that legacy or
REST is universally correct. This is a focused production-suitable initial
framework, not a completed exhaustive validation program.

Traceable implementation instructions are in
[`tests/behavioral/README.md`](../tests/behavioral/README.md); the acceptance
decision is recorded in [ADR 0014](adr/0014-behavioral-regression-testing.md).
No legacy or REST production business logic was modified on this branch.

## 1. Verified architecture findings

### Actual execution paths

| Area | Verified implementation |
|---|---|
| Legacy entry point | `cgi/sauron.cgi`, Apache `mod_cgid` through `ScriptAlias /cgi-bin/`. It opens the database, authenticates, loads selected server/zone state, loads `Sauron/CGI/*.pm`, and invokes `menu_handler`. |
| Legacy validation/operations | `Sauron::CGI::Utils::{add_magic,edit_magic,delete_magic}` invokes `form_check_form`, then add/update/delete handlers in `Sauron::CGI::{Hosts,Zones,Nets,ACLs,Servers}`. Selected reverse-zone transform is implemented in `Zones.pm`; catalog TTL/minimum zeroing is there too. |
| Legacy/common logic | `Sauron/BackEnd.pm` uses the common DB layer and marker-format entries. It is shared with legacy CLI import/export functions. |
| REST execution | `sauron_api/lib/SauronAPI.pm` loads Mojolicious::Plugin::OpenAPI, config, DB, and before-dispatch authentication. `POST /api/v1/auth/login` requires email/password. Controllers expose real HTTP endpoints and use repositories. |
| REST-specific behavior | `sauron_api/lib/SauronAPI/Repository/` provides bound-SQL reads and mainly delegates writes to BackEnd. `Repository::{Acl,Vlan}` contain sanctioned corrected transactions/intent not present in BackEnd. `FieldCodec` translates JSON values to/from legacy marker arrays. |
| DB access | `Sauron::DB-DBI.pm` (`Sauron::DB` symlink) wraps DBI/Pg. Current cross-revision tests use a separately created schema on each side; no DB is mocked. |
| Schema and migrations | `createtables` includes `sql/*.sql`; `common_fields` is an inherited-column parent; API requires additional `bff_sessions.sql` and `personal_access_tokens.sql`. No separate multi-branch migration dependency is needed for this initial same-schema comparison. |
| Configuration generation | The actual `sauron` executable consults the DB and writes BIND zone files, `named.conf`, and `named.ca`; generated files are synchronous and renamed from temporary files. |
| Generator side effects | Serial calculation uses current local date/hour in `Sauron::Util::new_serial`. `--noupdateserial` outputs the computed serial without writing serial/serial_date to DB; the generator still updates `servers.lastrun`, so the domain snapshot is captured before generation. |
| Existing regression suites | Extensive TAP in `t/` and `sauron_api/t/`; useful golden exports in `t/25-dhcp-export-golden.t`, but `t/zone-canonicalize.pl` deliberately omits TTL and treats MX targets specially, so it cannot satisfy this task's TTL comparison requirement. The harness has its own TTL-preserving parser. |
| Current Compose/CI | Development Compose joins API, PostgreSQL, frontend, Apache/OIDC. `docker-compose.upstream.yml` also shows the legacy CGI is containerizable. `ci.yml` includes legacy unit/integration/E2E TAP tests and generator checks. None directly compares the real legacy and REST paths. |

### Representative traced operations

- **Host create/update**: legacy `add_magic` or Hosts edit handler performs CGI
  validation and IP checks, then `BackEnd::add_host` / `update_host`. The API
  Host controller resolves names and permissions, repository normalizes DB/API
  field types, JSON IP values use `FieldCodec`, and BackEnd writes the actual
  child rows. Subsequent `sauron --bind` resolves A records from `a_entries`
  and PTR records in reverse zones.
- **Zone create/reverse**: both the legacy create handler and repository perform
  CIDR-to-arpa conversion. Both catalog paths set `ttl=0` and `minimum=0`
  per RFC 9432. The API also applies its CGI parity enum/conditional rules.
- **ACL create**: legacy `ftype=12` encodes `mode/ip/acl/tkey/op/comment` into
  BackEnd rows. `SauronAPI::Codecs::aml()` performs equivalent API-to-marker
  translation. Ordered CIDR entries become ordered BIND ACL blocks.
- **VLAN delete**: legacy `delete_vlan` is the reference outcome; the API has a
  separately owned transaction documented in ADR 0009 to clean up IPv6 DHCP
  entries and dangling VMPS fallback values.
- **ACL detach-delete**: BackEnd deletes owner members and only updates
  `cidr_entries` WHERE `type>0`/`acl=$id`; repository also explicitly fixes
  nested `type=0` references, as documented by ADR 0011.

The shared paths are therefore useful but insufficient: most CRUD writes use
the same BackEnd and generator, so simultaneous changes can affect both sides
without generating any same-revision differential failure. Deliberate
repository corrections and encoding differences are likewise real, not
hypothetical.

## 2. Research: methods, alternatives, and sources

The following was evaluated against the repository above, not as a generic
testing checklist:

| Method | Fit and role |
|---|---|
| Differential testing | **Strong for path-specific bugs.** Direct legacy reference and REST candidate against reproducible independent fixtures. Compare semantic outcomes, not raw UI HTML versus JSON. |
| Characterization / golden master | **Strong default shared-logic protection.** Captures current behavior of each path independently in structured JSON, detects changes already present in an immediate predecessor, and makes behavior approval reviewable. |
| Approval testing / snapshots | **Suitable with explicit review only.** `update-golden.sh` is never run automatically by CI or in response to failures. Auto-accept would erase regressions. |
| Integration / end-to-end | Already the base of execution. Real HTTP, real DBI/Postgres, real generation, actual Apache/Mojolicious services. Legacy adapters submit CGI forms rather than sharing BackEnd calls. |
| Database state comparison | **Strong but structured, not raw-dump diffing.** Ordered table rows and columns keyed by `id` detect added/missing/changed entities, related rows, transactional leftovers, and audit history. |
| BIND comparison and validation | **Required, available, cheap.** Per-owner/type/rdata/ttl records; SOA distinct; named.conf/directive order retained; per-file `named-checkconf` and per-zone `named-checkzone` results. No live named instance or query path yet. |
| Cross-revision comparison | **Valuable on demand/PR, not mandatory on every push.** Exact Git refs, independent images/projects/bundles, identical current harness, SHAs in reports. Golden masters offer a cheaper default. |
| API contract testing | **Complementary, not sufficient by itself.** OpenAPI schemas ensure transport contract but can validate JSON equivalence while DB or generator is wrong in identical ways. Existing repo suites retain this role. |
| Property-based / stateful testing | **Defer.** Valuable next step after more operation adapters and counterexamples/exclusion explanation exist. Declarative sequential scenarios are a starting model; pure generator use would add a different framework without proven initial need. |
| Static review / AI-only parity analysis | Supporting review only, not an automated behavioral oracle. It cannot reliably observe transaction commits, generated files, aliases, or runtime normalization differences. |

Authoritative/useful source material:

- William M. McKeeman, *Differential Testing for Software*, Digital Technical
  Journal (1998): reference-vs-candidate comparison rather than assumed rules.
- Michael Feathers, *Working Effectively with Legacy Code* (2004),
  characterization tests: characterize actual behavior before changing legacy
  logic; golden data does not declare current behavior inherently correct.
- [Perl Test::More](https://perldoc.perl.org/Test::More),
  [Test2::V0](https://metacpan.org/pod/Test2::V0),
  [Test::Harness/prove](https://perldoc.perl.org/Test::Harness), and TAP.
- [Mojo::UserAgent](https://metacpan.org/pod/Mojo::UserAgent) and
  [Mojo::DOM](https://metacpan.org/pod/Mojo::DOM) for actual HTTP and HTML
  forms. [DBI](https://metacpan.org/pod/DBI), PostgreSQL
  [TRUNCATE](https://www.postgresql.org/docs/current/sql-truncate.html).
- BIND Administrator Reference Manual, `named-checkconf(8)` and
  `named-checkzone(8)`, supplied by `bind9-utils` and executed during tests.
- [RFC 9432: DNS Catalog Zones](https://www.rfc-editor.org/rfc/rfc9432.html)
  and repository-specific legacy/docs for catalog `ttl=0`/`minimum=0`.
- Sauron ADRs [0001](adr/0001-repository-layer.md),
  [0009](adr/0009-vlans-api.md), and [0011](adr/0011-acls-api.md) are the local
  behavioral decision record for differences that remain intentional.

Sources explain approach selection; repository tracing and observed execution
results are the primary evidence of actual project behavior.

## 3. Feasibility and suitability assessment

| Criterion | Evidence-based evaluation |
|---|---|
| Effectiveness | **High within covered operations.** DB audit/history, field changes, a_entries replacement, step outcome differences, A/PTR/TXT/CNAME values, TTL, config directives, missing files detected. |
| Coverage | **Partial.** 14 scenarios, 18 logical operation steps including a five-step forward/reverse workflow; comprehensive resource coverage not established. |
| Reliability | **Verified repeatedly.** Fixed initial IDs and epoch seeds; tmpfs independent DBs; narrow nondeterminism normalization; exact order where BIND semantics require it. |
| Implementation cost | **Moderate and now paid.** A real CGI adapter must handle login/session selection and form markers. An image rebuild and golden-approval procedure are mandatory. |
| Maintenance | **Moderate.** New operation adapters and per-resource fixtures are ongoing cost. No second language, browser automation, test data server, or extra testing framework required. |
| Extensibility | Good declarative scenario reuse in all modes; an unsupported operation explicitly prevents equivalence claims. |
| Perl compatibility | Excellent: DBI, Test::More, JSON::PP, Mojo::UserAgent/DOM, File::Temp, IPC::Open3 all existing or project-conventional. |
| CI compatibility | Uses what ubuntu-latest supplies plus Docker Compose; no host Perl or production credentials. GitHub execution not yet observed from here. |
| Execution time | Current complete mode is roughly 40s runner time plus image work (~30–60s cached locally, several minutes cold) per job; each cross-revision side is another run. Golden on push, two builds only PR/manual is rational. |
| Security | Dedicated synthetic everything, tmpfs database, no publishing ports/privileges, no OIDC or root-hint downloads, no persistent developer DB mounts. |
| Developer experience | TAP is familiar. JSON/JUnit plus per-field/difference text, exact ref/candidate identity, per-service logs. Approved vs unapproved difference category prevents silent tolerance. |

**Simpler alternatives.** Adding only integration tests to each side would be
weaker: it cannot tell a shared regression from a path divergence without a
reference, and conventional fixtures frequently use direct DB manipulation,
hiding CGI validation. Only snapshotting REST output would miss DB and BIND.
Only building two revisions per push adds cost but still needs the same fixtures,
adapters, normalization, and report logic. Property-based tooling is not a
substitute for the first small reliable characterization corpus.

Particular blockers ruled out by implementation/verification: CGI must not be
reimplemented—actual mod_cgid now works over HTTP; DB schemas can be replaced
atomically per scenario; the BIND program is synchronous; timestamps and serials participation require narrow normalization; independent Git archive
builds work without changing production code.

## 4. Technology selection

The framework is entirely **Perl** for scenario execution, adapters, DBI,
BIND collection/parsing, normalization, comparison, reports, and TAP. Shell,
SQL, YAML, Dockerfiles, `psql`, `named-checkconf`, and `named-checkzone` are
used for their normal native roles, not to replace Perl logic.

| Tool | Decision and reason |
|---|---|
| Test::More + prove/Test::Harness | Selected. TAP TODO cleanly distinguishes previously known but unapproved failures; no new testing framework. |
| DBI/DBD::Pg | Selected. Structured, deterministic table rows through the project's own driver family; `psql` only for deterministic DDL/seed loading. |
| Mojo::UserAgent + Mojo::DOM | Selected. Present with Mojolicious, supports cookie persistence and real CGI form extraction/submission. No browser or JS harness. |
| JSON::PP | Selected. Stable machine-readable bundles/golden files; canonical maps/rows, not dumps. |
| TAP/JSON/JUnit/plain text | All from one result model. Human diffs plus tool-friendly artifacts, no TAP-only unreadable golden text. |

Test2::V0 is viable but unnecessary; adding it would add a dependency without
needed value. No Python, JavaScript scenario runner, browser driver, or other
general-purpose language is introduced. The pre-existing Redocly bundling need
is built into the image so Mojolicious loads the exact current OpenAPI contract.

## 5. Docker and test architecture

```text
Scenario in Scenarios.pm
  |
  +-- TRUNCATE base fixture per target DB
  +-- real legacy HTTP CGI | real REST HTTP API
  |
  +-- DBI ordered relational snapshot (before generator)
  +-- temporary `sauron --bind --noupdateserial` output
  +-- named-checkconf + named-checkzone
  |
  +-- normalization -> structured comparator
  +-- TAP + report.txt + report.json + junit.xml + service logs
```

`postgres` uses tmpfs. `legacy-cgi` and `rest-api` independently load
`sauron_legacy` and `sauron_api`, both initialized from the checked-in schema,
API additions, and synthetic fixture. `runner` connects to all using synthetic
credentials and runs tests on demand. One application image supports three
entry-point roles because both paths share the same dependencies; process
identity and databases remain separate.

The image is built from `./configure && make install` rather than relying on the
host build tree or bind-mounting it. This prevents host root-owned artifacts,
relative configuration paths, and developer configs from leaking into tests.
Developer configuration files (`.env`, API credentials, credentials from a
Docker e2e stack) are not part of the test image or fixtures.
`named.root` is a local synthetic fixture (198.51.100/2001:db8 documentation
space), not a production download. Network BIND output only ever exists in a
`File::Temp` directory in the runner.

For cross-revision tests, each side gets a separate image, Compose project,
DB and tempdir. Reference code comes from `git archive`; its current harness
is deliberately overlaid from the candidate to prevent comparing different
scenario semantics. Candidate working-tree data is accurately labeled not SHA
if it is dirty. Unsupported or missing scenarios are separately reported.

## 6. Implemented coverage

| Scenario | Covered behavior |
|---|---|
| `host_create_basic` | Create host/IP/MAC; `a_entries`; A + PTR output and metadata. |
| `host_update_ttl_and_ip` | Modify TTL/IP with forward/reverse flags; exact DB and TTL changes in both A/PTR records. |
| `host_delete` | Delete host, related rows, zone rdate, and generated record disappearance. |
| `host_create_auto_ip` | Net-based automatic IP selection, range behavior, A/PTR generation. |
| `host_create_duplicate_conflict` | Rejected duplicate without partial DB/BIND changes. |
| `host_create_invalid_ip` | Invalid input rejection without partial state. |
| `host_create_txt_record` | Type-13 TXT host and generated TXT. |
| `host_create_cname_alias` | Type-4 CNAME alias and generated CNAME. |
| `zone_create_master_and_reverse_workflow` | Five sequential operations: create/update master, CIDR reverse-zone creation, host create, TTL update; both forward and reverse output. |
| `zone_create_catalog_rfc9432` | Type-C catalog defaults/zone generation. |
| `net_create_subnet` | Network creation with CIDR/type metadata. |
| `acl_create_and_bind` | Ordered CIDR, negated CIDR, nested built-in reference and generated ACL block. |
| `acl_delete_detach_deviation` | Legacy/reference nested-delete state versus sanctioned ADR 0011 correction while BIND matches. |
| `vlan_delete_cleanup_deviation` | DB DHCPv6 and VMPS fallback cleanup correction from ADR 0009, not hidden under a blanket exception. |

Two ADR-backed approved deviation handlers pass with an explicit diagnostic.
Eight normal-mode scenario results currently have known (unapproved) history
or representation differences. They are *not* counted as equivalence; CI prints
all details and supports strict enforcement.

## 7. Verification results

All listed results were actually executed locally using Docker and Compose;
verify no claim beyond that:

1. **Repeatable full mode**: two consecutive full runs passed after
   normalization refinement. Final CI-command-equivalent run:
   **43 TAP assertions, PASS**; result model
   `total=42 pass=32 pass_with_approved_deviations=2 known_inconsistency=8 fail=0 unsupported=0 infra=0`.
   (The 43rd assertion verifies scenarios actually ran.)
2. **Repository-level controlled mutation — detected**: temporarily set
   `$rec{ttl}=3600` in Repository::Host create/update. `host_update_ttl_and_ip`
   failed expectedly in *both* `legacy_vs_rest_api` and REST golden mode with
   `hosts.id=3 ttl` reference 600/candidate 3600 and both A/PTR TTL differences.
   Exit 1; mutation reverted.
   The legacy path continued its approved golden baseline.
3. **Shared-business-logic controlled mutation — detected twice**: temporarily
   set `alevel=42` in `BackEnd::add_net`. Both legacy and REST golden results
   failed with `nets.id=11`, reference 0/candidate 42. Same-revision diff passed
   (expected; both changed identically). Independently built ref `0b9fa46`
   versus dirty candidate bundles also reported the same difference in both
   paths and exited 1. Mutation reverted.
4. **Cross-revision positive/control check**: `net_create_subnet` and
   `host_update_ttl_and_ip` each on both paths produced four PASS comparisons,
   exit 0.
5. **BIND-only mutation attempt — not detected, and not claimed as a
   regression**: a TXT print change was tried without populating
   `BEHAVIORAL_SCENARIOS`; zero selected scenarios meant that **no operation
   ran**, so the test was about selection failure, not whether a specific BIND
   regression is hard to detect. A guard now explicitly fails an unmatched
   selector. Proven BIND comparison sensitivity comes from negative #2's
   exact A and PTR TTL diagnostics.
6. All framework Perl modules/programs pass `perl -wc`.
7. **Production diffs after negative experiments**: no changes in `sauron`,
   `Sauron/`, or `sauron_api/lib/`.
8. **Repeatability and normalization pitfalls actually observed**:
   Perl-hash order made history text unstable (now sorted); `checkconf` needed
   an existing directory path (now rewritten only in a temp validation copy);
   seed NS rows initially targeted a wrong table reference (fixture corrected);
   timestamp/metadata login-only fields are narrowly normalized.

`BEHAVIORAL_STRICT_KNOWN=1` disables the special known issue classification;
known discrepancies then fail as unexpected differences, never renamed PASS.
The default makes baseline stability possible while requiring those items to
be separately reviewed. Cross-revision and golden modes never suppress ADR
deviations or known path differences.

## 8. Discovered inconsistencies already present

These are **findings for review, not fixes or newly established decisions**:

| Finding | Observed behavior |
|---|---|
| `known-host-history-missing-in-api` | Legacy host add/edit/delete calls `update_history(type=1)`; Repository::Host has no equivalent audit write, so API misses audit rows present in reference. |
| `known-api-missing-set-muid-msid` | API context sets muser but not muid/msid, so BackEnd zone history records uid=-1/sid=-1 instead of authenticated identity. |
| `known-zone-update-history-name` | Repository update omits zone name in the update record sent to BackEnd, generating `name: ID=n` rather than the name. History info differs. |
| `known-expiration-zero-vs-null` | Legacy CGI form parser writes explicit integer 0 where omitted JSON/API inputs persist expiration NULL. DNS content unaffected. |
| `known-a-entries-replace-all-on-update` | On the tested update, legacy keeps the existing A-entry ID and comment, API reinserts to a new ID with NULL comment. Generated BIND state agrees. |
| `known-legacy-cgi-disable-missing-ip` | On this seeded type=1 with IP, legacy CGI Disable passes no IP to `update_host` at current BackEnd (-27) and is rejected, while API preserves addresses along with update and succeeds to reservation (API then removes A/PTR via DB/generator expectations). Removed from default CI suite as a genuine uncovered behavior gap, not suppressed in normalization. |

No application fixes were made for these outcomes because that requires
separate review/priority decisions. When reviewers resolve one of them,
delete or narrow its registry predicate *after* confirming the full scenario
output has no remaining unexpected difference.

## 9. GitHub Actions integration and required checks

`.github/workflows/behavioral-regression.yml` has two jobs:

- **Legacy vs REST API + golden masters**: on relevant push/PR paths and
  manual dispatch. Uses the exact Compose build/start/run commands, TAP exit
  status, artifacts, logs, and cleanup-on-always.
- **Reference vs candidate Git revisions**: on PR only or manual with an
  explicit reference input; obtains the PR base SHA and exact checkout SHA,
  builds distinct codebases, captures both bundles, and reports using same
  harness.

Permissions are `contents: read`, checkout uses no persisted credentials,
there are no privileged services or host ports, timeout limits are 25/45 min,
superseded runs within the same event/ref are canceled (push and PR are distinct), and no production
secret is referenced. Cache was intentionally omitted initially; image/build
reproducibility and reliable cleanup are more important than speculative time
savings. BuildKit layer caching can be added after measuring cold runs.

Test report JSON/JUnit binds have no sensitive real infrastructure data.
Approved required check suggestions: the two job names above. **Do not install
required status checks before a successful observed GitHub run.**

**Verification status limitation:** the workflow itself has not run on
GitHub-hosted actions. Its primary Compose sequence and independent
cross-revision capture have been exercised successfully locally on the same
Linux/Docker Compose stack. This is strong portability evidence but not a
claim of a GitHub Actions execution.

## 10. Maintenance, risks, and recommended next steps

The important ongoing cost is adapter upkeep for new operations, not adding
mocks. A new resource should start with one representative create/edit/delete
sequence, seed it through SQL where permissible, exercise through the original
menus not direct BackEnd for differential testing, then review golden output.
Prefer additional failing/edge cases over engineering a huge cross-mode
framework.

Known limitations:

- Current resource/operation corpus is focused, no argument for general
  coverage parity. List/search sorting, permissions and RHF restricted users,
  server, groups, templates, User management, approval workflows, TSIG/TLS,
  host copy/move, and printer paths need separate scenarios.
- DHCP/ISC and KEA files are out of the initial snapshot, although they are
  logically same-pattern extension using the generator and its `--check`.
- Config/zone validity and record comparison are executed; **no live named
  process or DNS-query load is asserted** in this initial version. Running BIND
  isolated to test SOA/serve behavior may add coverage at extra complexity.
- Current golden/cross-revision operation comparisons assume compatible
  logical schema/fixture across revisions. Future schema migration review must
  either centralize migration in entry points or mark comparisons
  `UNSUPPORTED`; not silently compare unrelated rows.
- Golden JSON rows can be mechanically inspected but larger scenarios make
  approval review heavier. Keep fixtures small and avoid unrelated baseline
  churn.
- HTTP errors 5xx are classified as infrastructure/reconciliation errors, not
  automatically as API validation equivalence.
- Known-issue default statuses are informational/TODO. Enabling required check
  policies must not imply they are approved behavior.

Recommended order: add GitHub Actions discovery/branch protection once tested;
resolve unapproved findings through normal review; implement DHCP/KEA and
remaining core DNS CRUD adapters; add golden-approval contributions to the
project's contributor workflow; broaden property/stateful coverage only when
there is enough operation coverage to make discovery efficient.
