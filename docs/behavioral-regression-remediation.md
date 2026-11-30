# Behavioral regression review: remediation and verification

Scope: the independent review of `74f4b17`. Only the test harness, CI and documentation changed. CGI, API, database business logic and the production generator did not. The eight unapproved parity results remain unapproved.

## Findings and checks

| Review ID | Change and verification |
|---|---|
| BR-01 | Every observation requires a successful generator, `named.conf`, hints, the seed zones and the scenario's additional zones. `named-checkconf -z` and canonical `named-checkzone` dumps must succeed. Errors identify the command and exit status or missing file. `failure-paths.t` runs the differential-only TAP entry point with a successful no-output generator and checks nonzero exit and diagnostic. |
| BR-02 | BIND, not a whitespace splitter, expands master-file syntax. The observer retains SOA owner/class/TTL, exact canonical RDATA (including quoted spaces), effective RR TTL and zone default TTL. SOA mutation and quoted TXT checks below and in `guards.t`. |
| BR-03 | Non-zone/non-main output, including `named.ca` and generated includes, has a content digest. File/include references in the generated config must resolve in the output tree; no generated symlinks. The hints timestamp banner alone is removed from its digest. The hint-address mutation failed both historical comparisons. |
| BR-04 | Both captures and comparisons use the selected scenario plan. Unknown selectors (including partial CSV matches), missing required paths, wrong steps, wrong versions and missing parsed zones cannot yield successful equality. The comparison CLI is tested on identical incomplete bundles and a complete positive control. |
| BR-05 | Parity compares planned semantic outcomes. Each path must independently meet its operation/status contract; history additionally compares selected response fields, CGI diagnostics and REST error detail. An HTML login page does not qualify as a JSON success. The conflict mutation and a permanent CLI check reject 403 in place of 409. This is not exhaustive response-schema coverage. |
| BR-06 | The optional dispatch job requires a nonempty reference. Artifact paths are fixed job-specific directories, never derived from step outputs. Upload checks directory existence even on failure. YAML and job guards checked locally; hosted dispatch remains unverified. |
| BR-07 | Test-Dockerfile-specific **allowlist** of build inputs applies to both local and revision images. A disposable BuildKit context with empty canaries verified that `sauron` was included and `.env`, a local key, `apache/tls/server.key` and `sauron_api/sauron_a_p_i.yml` were excluded. No credential contents inspected. |
| BR-08 | Approved snapshots mount read-only. Explicit update validates the complete plan and publishes a new `proposed/` directory by rename, not incremental writes to `expected/`. Manifest identifies producer, harness, fixture and format. The golden-update failure test checks nonzero exit, DB diagnostic and absence of an approved or partially staged set. |
| BR-09 | Unfiltered push/PR triggers include CGI, SQL and build files. Concurrency cancels superseded runs within an event/ref; push and PR checks are distinct. Static verification only. |
| BR-10 | Manual input is passed via environment, not expanded into shell source. The local and CI wrapper resolves commit objects with `--verify --end-of-options` and archives the resolved SHA. Exact-revision Compose control passed. |
| BR-11 | Nonseed positive timestamps must be in the scenario's clock interval. Only fixture-compatible generated serials at the observed hour boundary above the seed normalize; an arbitrary suffix does not. Old timestamps and a same-day `99` suffix are negative tests. Different serial-generation regimes require their own contract. |
| BR-12 | Exact per-scenario diffs in `fixtures/parity-differences.json` replace wildcard row predicates. They pin row ID and full old/new values, separately labeling ADRs and known issues. The VLAN-delete fixture also seeds a surviving DHCPv6 row on another VLAN. An unrelated removal cannot match the ADR. No allowances in historical checks. |
| BR-13 | Include empty domain tables and assert required table/column presence (`fixtures/columns.json`). Static lookup, news and lease data must equal their reseeded values on each individual path. Missing differs from NULL. This remains a data comparison, not a type/index/sequence-state or migration test. |
| BR-14 | Combined child output is drained during execution, under a deadline with a kill grace period. Exec/wait errors and signals cannot be successful exits. Tests cover a signaled Perl subprocess and stderr larger than a pipe buffer. |
| BR-15 | Checked report creation/write/close, required files, retained `suite.tap`, JUnit skipped for unapproved TODOs and failure for required unsupported cases. Tests cover an invalid output directory and a failed write; baseline JUnit has 42 results, **8 skipped**, not 42 passes. |
| BR-16 | CGI uses a dedicated cleaned socket path and Apache error logs go to container stderr. Restarting the disposable CGI service returned to healthy and subsequent requests succeeded. |

## Snapshot migration

`2cb23dd` is the snapshot-only commit. Built a clean `git archive` of application `0b9fa460705b928771e5b24600c1647975e8233a` with only the harness overlaid from `bdd4aaa`. Captured into a separate directory; no mutated source or failed observation participated. Checked all 28 old/new pairs before replacing the set: prior step fields, included DB rows, config/file lists, previously represented SOA fields and resource records matched. The one fixture change is intentional: DHCPv6 row 3 survives on VLAN 1 on **both** paths of the VLAN-delete scenario. Existing path differences persist. Format 2 adds evidence not derivable from the old JSON; see `tests/behavioral/expected/manifest.json` for provenance.

## Local verification

`tests/behavioral/bin/run-tests.sh` ran twice on `54f2ad6` in separate disposable Compose projects: **76 TAP assertions**, exit 0 each (50 s and 48 s in `prove`, excluding stack startup/teardown). The structured result arrays matched exactly. All 29 approved files (28 observations and manifest) remained byte-identical across both runs. Of 42 comparisons, 32 passed, 2 matched documented ADRs, 8 were TODOs, none were unexpected, unsupported or infrastructure errors.

A final complete run on `e5edc27`, including the additional report write-failure guard, passed **77 TAP assertions** (51 s in `prove`) with the same behavioral counts and eight JUnit skips.

Two scenarios (`net_create_subnet,zone_create_master_and_reverse_workflow`) on separately built `0b9fa46` and `bdd4aaa` gave **4/4 cross-revision passes**, exit 0. `guards.t` additionally exercises the CLI with incomplete and altered evidence. `failure-paths.t` invokes the actual TAP/capture entry points. Run the **whole** test directory sequentially; do not parallelize writers against the same seeded databases.

| Isolated change | Differential / CGI golden / API golden | Exit |
|---|---|---:|
| SOA TTL 3600 → 17, generator only | pass / fail / fail (`SOA.ttl`, both seed zones) | 1 |
| Hint A address → `192.0.2.99`, generator only | pass / fail / fail (`named.ca` content digest) | 1 |
| Duplicate-host conflict → forbidden, API only | fail / pass / fail (`http_status: expected 409, got 403`) | 1 |
| `add_net` writes `alevel=37`, both applications | pass / fail / fail (`nets.alevel`) | 1 |
| Change a zone-file comment only | pass / pass / pass | 0 |

These mutation runs used separate generator copies or replaced modules **only inside disposable test containers**. Containers were recreated before the final clean base capture. No production service or remote branch was used.

**Not verified here:** hosted Actions PR execution, dispatch without a reference and branch protection. Observe these on GitHub before requiring either check. Additional restricted-user/RHF, intermediate-state rollback, DHCP/KEA, live DNS and historical schema-migration scenarios remain follow-up coverage rather than consequences of a passing suite.
