# Sauron behavioral regression testing

This directory contains an isolated, real-HTTP, differential and golden-master
test environment for Sauron. The **legacy Apache CGI application itself** is
the compatibility reference; the **actual Mojolicious REST API** is the
candidate. `Sauron::BackEnd` is not reimplemented by the harness.

Research, rationale, verified results, discovered inconsistencies, and known
limitations are documented in [../../docs/behavioral-regression-research.md](../../docs/behavioral-regression-research.md).
See the [review remediation and mutation results](../../docs/behavioral-regression-remediation.md) and the [follow-up response/serial remediation](../../docs/behavioral-regression-followup-fixes.md) for the baseline and verification. The architecture decision is recorded in **ADR 0014**.

## What is executed

For each scenario, the Perl runner:

1. Replaces the target database with deterministic fixtures using
   `TRUNCATE ... RESTART IDENTITY CASCADE` + `base_seed.sql`.
2. Logs in to the real `cgi-bin/sauron.cgi` or calls `POST /api/v1/auth/login`,
   then executes the exact same logical operations on independent HTTP
   servers and independent PostgreSQL databases.
3. Reads the complete domain database state through DBI before calling the
   configuration generator.
4. Runs the actual `/usr/local/sauron/sauron --bind --noupdateserial`
   generator against that database.
5. Parses zone records while preserving TTLs, preserves `named.conf` and ACL
   ordering, and executes `named-checkconf` and `named-checkzone` against
   isolated output files. BIND's full-format canonical dump retains effective SOA TTL and quoted RDATA. Other generated files, including the referenced root hints, are compared by digest. Missing config, expected zones, file content, or failed validators invalidate the observation even when both sides agree.
6. Produces a structured comparison, TAP, a detailed text report, JSON, and
   JUnit XML.

There is no mocked database, repository, CGI, configuration generator, or
BIND validator. No production database, DNS server, OIDC provider, API
credential, host installation, or external network service is required at
runtime.

## Services

`tests/behavioral/docker/compose.yml` defines:

| Service | Purpose |
|---|---|
| `postgres` | Dedicated, synthetic test data on tmpfs; two logical test databases |
| `legacy-cgi` | Real Apache/mod_cgi execution path, database `sauron_legacy` |
| `rest-api` | Real Mojolicious API server on port 3000, database `sauron_api` |
| `runner` | Perl DBI client, HTTP adapters, generator, validators, and comparator |

The application image runs `./configure && make install` internally. This
avoids leaking build artifacts into, or depending on, the developer tree. It
has no host source bind mount during normal tests. `named.root`, user
credential hashes, and every entity in the fixture are synthetic.

## Optional local execution

Docker Compose is the only prerequisite. `run-tests.sh` is only a convenience
wrapper around the following commands; GitHub Actions invokes that same wrapper.

### Complete environment (recommended)

```bash
# Build the image once
docker compose \
  --project-directory tests/behavioral/docker \
  -f tests/behavioral/docker/compose.yml build

# Start the real legacy and REST services and wait for health checks
docker compose \
  --project-directory tests/behavioral/docker \
  -f tests/behavioral/docker/compose.yml \
  up -d --wait postgres legacy-cgi rest-api

# Run TAP and emit reports into tests/behavioral-reports/
docker compose \
  --project-directory tests/behavioral/docker \
  -f tests/behavioral/docker/compose.yml \
  run --rm runner prove -lv /srv/sauron/tests/behavioral/t

# Optional service logs
mkdir -p tests/behavioral-reports
docker compose --project-directory tests/behavioral/docker \
  -f tests/behavioral/docker/compose.yml logs --no-color \
  > tests/behavioral-reports/services.log

# Always dispose of the test stack afterward
docker compose \
  --project-directory tests/behavioral/docker \
  -f tests/behavioral/docker/compose.yml \
  down -v --remove-orphans
```

The short equivalent (build, startup, TAP, logs, and cleanup) is:

```bash
tests/behavioral/bin/run-tests.sh
```

Select modes and scenarios using environment variables:

```bash
BEHAVIORAL_MODE=legacy_vs_rest_api tests/behavioral/bin/run-tests.sh
BEHAVIORAL_MODE=golden_master BEHAVIORAL_SCENARIOS=host_update_ttl_and_ip \
  tests/behavioral/bin/run-tests.sh
```

Scenario IDs must match `lib/SauronBehavioral/Scenarios.pm`. A filter that
contains even one unknown ID fails. Cross-revision comparisons require both paths for every selected ID, even when both bundles omit the same observation.

## Test modes and CI policy

| Mode | What it detects | Trigger |
|---|---|---|
| `legacy_vs_rest_api` | Path-specific differences in semantic operation outcomes, the declared REST response contract, DB state, and generated BIND data | Push and pull request |
| `golden_master` | Behavior changed against approved per-path snapshots, including shared logic changed in both paths simultaneously | Push and pull request |
| `cross_revision` | Behavior changed between exact Git revisions, with the same harness on both | Pull request, or manually with `reference_revision` |

`legacy_vs_rest_api` and `golden_master` run with `BEHAVIORAL_MODE=all`.
Parity-only mode does not compare complete REST response bodies against saved
historical responses. It validates the operation-specific response contract,
then compares semantic outcomes, DB state, and BIND output. Use golden or
cross-revision mode when a claim requires full historical response equality.
Normal CI runs `all`, so both response comparisons are active.
Non-zero TAP/JSON status fails the job. Pull requests compare the PR base SHA
against the candidate revision prepared by `actions/checkout`.

CI builds the reference with `git archive`. The reference uses its own
application code but the candidate's current `tests/behavioral` harness, so
identical scenarios and comparison logic are used on both revisions. Reports
record both exact SHAs; scenarios missing from a bundle are `UNSUPPORTED`,
not equivalent.

## Golden-master approval

Golden files are checked into `tests/behavioral/expected/`. They are **never**
regenerated by CI or an ordinary failing test.

To approve an intentional behavioral change:

1. Run `tests/behavioral/bin/update-golden.sh` explicitly on a correctly
   reviewed application tree.
2. Inspect `git diff --no-index tests/behavioral/expected "$report_dir/proposed"` using the directory printed by the command. A difference exits 1. Capture uses the full plan, stages only complete validated observations, and never modifies the read-only approved directory.
3. Explain the intended change in the commit message/PR.
4. Once reviewed, copy the complete proposed set (including `manifest.json`) into `tests/behavioral/expected/` and commit the snapshot diff separately. The manifest identifies the application revision, fixture digest, harness content digest and format.
5. Obtain review approval. A snapshot update must not be hidden as a CI fix.

Format 3 preserves the full REST resource object returned by successful create/update operations, normalized only for intended time/serial markers. `ResponseContract.pm` checks response semantics against each operation's inputs and the current scenario: host IP arrays and forward/reverse flags, retained metadata, alias and group values, ordered ACL members, zone transforms and subnet properties. Automatic allocations must fall within the supplied subnet and seeded allocation range. Missing or incorrect fields fail even if database and BIND state remain correct. HTTP structure is not compared with legacy HTML.

Snapshots preserve all compared domain rows, ordered `named.conf` lines, each
zone's RRset with TTLs, SOA parameters, generated file lists, and validator
status. If a snapshot cannot be produced reliably, it must be fixed or
removed explicitly—not regenerated merely because behavior changed.

## Approved deviations vs. known inconsistencies

`lib/SauronBehavioral/Deviations.pm` deliberately separates two concepts:

* **Approved deviations** are narrow assertions backed by documented ADR
  decisions. They produce `PASS_WITH_APPROVED_DEVIATIONS`. Approved
  deviations apply only to legacy-vs-REST comparison, never to golden or
  cross-revision checks, where legacy and API may legitimately be different.
* **Known pre-existing inconsistencies** have no approved decision. They
  produce `KNOWN_INCONSISTENCY` (a TAP TODO by default), with detailed
  diagnostics. They are not endorsed behavior. To require their resolution:

  ```bash
  BEHAVIORAL_STRICT_KNOWN=1 tests/behavioral/bin/run-tests.sh
  ```

A matched known issue does not suppress BIND output, unrelated rows, or
unrelated fields in the same scenario. A developer who resolves a known issue
may now get a clean parity result; the old per-path golden still detects a change. Remove the obsolete entry from `fixtures/parity-differences.json` through review. Never refresh this ledger automatically: entries match the scenario, row ID and complete old/new values.

## Normalization

Normalization is intentionally narrower than the comparison surface:

* Nonseed positive timestamps in the dynamic columns must fall within the observation interval before becoming `<TIMESTAMP>`.
* New serials must match a fixture-compatible `YYYYMMDDHH` in that interval and exceed the seed; the seed values are preserved. Other increments or serial rules require an explicit fixture/contract change.
* `history.sid` and Perl-hash order in its textual `Changes:` list are made
  deterministic, without dropping history rows.
* Only the synthetic login user's `last`/`last_from` login-audit fields are
  normalized. Other user table fields and other users remain strict.
* REST response date/time fields are replaced with bounded markers without discarding null/present distinctions. Zone serials follow the same rules as the database snapshot.
* `named.conf` retains directive order (which is significant for ACLs), and
  removes only the generated version/time/user header banner. No TTL is ever
  discarded. `--noupdateserial` computes, but does not write, the generated
  serial in both paths.

## Database scope

All public-schema application rows are collected deterministically in
canonical order. Tables inherited from `common_fields` and `pokemon` are
parents, not separate domain entities. Exclusions are declared and justified
in `lib/SauronBehavioral/DB.pm`:

* Login/session plumbing: `utmp`, `lastlog`, `bff_sessions`, and
  `personal_access_tokens` (different transports).

Empty tables are retained. The required columns of the base schema are in `fixtures/columns.json`. Static data (`settings`, `root_servers`, `ether_info`, `hinfo_templates`, `leases`, `news`) must also be unchanged from the seeded state on each path. This is not a sequence, schema type, index, or migration test.

Before and after each generator invocation, `SerialGuard.pm` reads and compares only zone IDs, `zones.serial` and `zones.serial_date`. Both reads must succeed, and NULL-safe equality is required because `--noupdateserial` computes but must not persist serial changes. The application DB snapshot remains before generation; other generator maintenance effects are not governed by this check. The guard evidence is included under `bind.serial_guard`, and observation admission revalidates its per-zone invariants. These raw guard values are not timestamp- or serial-normalized; this preserves evidence of changes that a normalized comparison could hide.

`history` is **included**, which is how audit differences were discovered; it
is not silently excluded as "irrelevant stuff".

## Adding a scenario

1. Add an entry to `lib/SauronBehavioral/Scenarios.pm` with an ID, description,
   optional additional SQL, and sequential `op`/`params` steps.
2. If needed, implement matching semantic operations in
   `lib/SauronBehavioral/LegacyCGI.pm` and `RestAPI.pm`. Do not bypass the
   legacy UI handler by calling `BackEnd` when testing compatibility.
3. Start with deterministic synthetic entities in `base_seed.sql` or
   scenario-specific SQL; avoid environmental IDs and timestamps.
4. Run `legacy_vs_rest_api` on both paths before approving the baseline.
5. Generate the new scenario's snapshot explicitly with `update-golden.sh`.
6. Review the generated DB/BIND content in the snapshot to ensure it exercises
   the intended behavior, then commit.
7. Prove the test sensitive with a temporary mutation; revert it afterward.

Unsupported adapter operations result in `UNSUPPORTED`, never a passing
comparison. Infrastructure errors are distinct from behavioral differences
and include service logs in the report directory and CI artifacts.

## Cross-revision execution outside CI

Compare any reference Git ref against a working tree:

```bash
BEHAVIORAL_SCENARIOS=net_create_subnet \
  tests/behavioral/bin/compare-revisions.sh HEAD
```

Or compare two explicit refs:

```bash
tests/behavioral/bin/compare-revisions.sh \
  origin/modernize/rest-api my-candidate-branch
```

Reports are written to `tests/behavioral-reports/cross-revision/`. The script
uses independent images, Compose project names, databases, and disposal. A
dirty working tree is labeled distinctly as `working-tree(...)`; there is no
pretense that it is the HEAD commit.

## Reports

`tests/behavioral-reports/` is gitignored and remains available after cleanup:

- `report.txt`: scenario, mode, revisions, component outcomes, each diff,
  approved deviations, and known issues.
- `report.json`: the same data machine-readably, for tooling/AI agents.
- `suite.tap`: captured `prove -lv` output, including the harness guard tests.
- `junit.xml`: known unapproved inconsistencies are skipped/TODO; missing required coverage is a failure.
- `legacy-cgi.log`, `rest-api.log`, `postgres.log`: diagnostic evidence.
- For cross-revision runs: both complete behavioral bundles, comparison
  reports, and each stack's service log.

Recommended required checks for branch protection:
`Legacy vs REST API + golden masters` and `Reference vs candidate Git revisions
(PR or manual)`. Enabling protection requires observed GitHub runs first.

## Verification disclaimer

Local Docker/Compose execution of CI commands is verified; **GitHub Actions
itself has not been executed from this environment**. Read the research report
for exact negative-test results, including a non-detecting scripted BIND
experiment that exposed the need to verify scenario selection. Do not treat
unexecuted operations or uncovered workflows as equivalent.
