# Follow-up remediation: REST responses and generator serial persistence

Scope: BR-05A and BR-17 from the behavioral regression follow-up review. The changes are restricted to the behavioral harness, its tests, snapshot data, and documentation. CGI, REST controllers/repositories, BackEnd business logic, and the production generator were not changed.

## BR-05A: meaningful REST response evidence

`SauronBehavioral::RestAPI` now retains the complete returned REST resource for successful create/update calls. Empty 204 responses remain empty. Rejections retain the error kind and diagnostic list; a login redirect or HTML response cannot impersonate a successful JSON result.

The **format-3** observation adds this per-path evidence. `ResponseContract.pm` supplies operation-specific admission checks derived from scenario input and the current fixture state:

- For addressed hosts, every returned IP entry must contain an address and forward/reverse flags with the correct count and values. Automatic allocation must fall within the requested subnet and the seeded allocation range.
- Host metadata covers group representation, alias/CNAME targets, relevant comments, and TXT entries. Sequential host create/update operations are validated against their own step parameters, not incorrectly against only the host's final TTL.
- Network responses include actual boolean flags, VLAN sentinel/name values, and calculated subnet allocation ranges.
- Zone responses include the transformed name, reverse flag/reverse network, relevant TTL settings, and catalog-zone zero values.
- ACL responses preserve ordered members, nesting targets, deny flags, comments, and reference count.

The full normalized REST resource is compared in same-path golden and cross-revision modes. Timestamped fields and generated serials receive bounded, documented markers; null and empty values are not conflated.

Legacy-versus-REST differential comparison still uses transport-neutral operation outcomes plus database and BIND state. It does not compare raw REST JSON to CGI HTML. Observation admission is separate from that differential comparison: an invalid REST response prevents a result from being accepted as valid evidence, even when its database and generated output remain correct.

The approved directory remains read-only in normal runs. A staging operation must validate every selected operation, both required paths, expected output files, and all record contracts before publishing a complete `proposed/` set. Format-2 observations are not accepted as substitutes for missing format-3 evidence.

## BR-17: a real before/after serial invariant

Generator collection invokes `SerialGuard::assert_zone_serial_guard` with the actual generator call as its callback. The sequence is:

1. Query `zones.id`, `zones.name`, `zones.serial`, and `zones.serial_date` on the target database.
2. Execute the real `sauron --bind --noupdateserial` callback.
3. Query the same fields through a new DBI statement/connection.
4. Compare all rows and fields with NULL-safe semantics, using **raw** values rather than normalized generated-file serials.

Any change rejects collection with the zone name, field, and before/after values. An added/removed zone or an unreadable query also fails. Missing `serial_guard` evidence or one of its two required maps is not accepted, and observation admission rechecks the invariant before any comparison or approval.

The application database snapshot remains the post-operation, pre-generator snapshot. This guard does **not** require every database table to be frozen during generation: legitimate generator maintenance outside the zone serial fields is not suppressed or dragged into the application snapshot. Its scope is precisely the documented `--noupdateserial` persistence contract.

For the post-read failure branch alone, the guard accepts a reader callback in its unit test. Ordinary collection uses the default DBI reader; production generation and HTTP integration do not use a fake database or mocked generator.

## Snapshot migration and provenance

The format-3 set was recaptured from a clean `git archive` of application `0b9fa460705b928771e5b24600c1647975e8233a`, with the reviewed harness overlaid in a separate staging directory. It was not captured from a mutated application tree. Before installation, a comparison checked every previously represented step field, database row, named.conf directive, resource record, SOA field, validator status, and generated-file list/hash against the approved set. The new evidence was reviewed separately, and the snapshot replacement is recorded in commit `a71d981`.

The approved observations and `expected/manifest.json` identify the application revision, harness revision, harness content digest, fixture digest, and snapshot schema. The manifest records provenance; it is not an assertion that the current working tree is identical to the producer. Ordinary tests do not regenerate observations or alter this metadata.

## Negative and positive controls

The following controls used real HTTP operations and real generation with disposable applications and synthetic data:

| Control | Differential / legacy golden / API golden | Process result |
|---|---|---:|
| Remove `ips` from the REST host-create response only | `FAIL / PASS / FAIL` | 1 |
| Return an incorrect CNAME in the REST response only | `FAIL / PASS / FAIL` | 1 |
| Return an incorrect ACL member in the REST response only | `FAIL / PASS / FAIL` | 1 |
| Duplicate host response `409` becomes `403` | `FAIL / PASS / FAIL` | 1 |
| Emit SOA TTL `17` in generated zones | `PASS / FAIL / FAIL` (`SOA.ttl`) | 1 |
| Change the root-hints A address | `PASS / FAIL / FAIL` (`named.ca` digest) | 1 |
| Make the generator persist zone serials | `INFRA_ERROR / INFRA_ERROR / INFRA_ERROR` with old/new serial values | 1 |
| Shared BackEnd mutation writes `nets.alevel=37` | `FAIL / FAIL / FAIL` | 1 |
| Change only a zone-file comment | `PASS / PASS / PASS` | 0 |

The shared-field case demonstrates that both distinct decisions are preserved: the legacy golden reports `nets.alevel` `0 -> 37`, while the strengthened REST response contract rejects `response.alevel` `0 -> 37` and therefore rejects differential admission before claiming equal SQL state. It is not silently converted into a pass.

The actual serial-write mutation was also demonstrated before correction: an incorrectly placed guard could read twice after generation and accept the result. After routing the generator through the guard callback, the real run rejected, for example, `10.10.in-addr.arpa` serial `'2025010101' -> '2026120208'`. A second direct read retained the changed serial for inspection, proving where the database write occurred. No intentionally broken production source is committed.

## Verification on `345b0ab`

Two complete clean invocations of `tests/behavioral/bin/run-tests.sh` returned **101/101 passing TAP assertions**, in 103 s and 109 s. Their structured behavioral result arrays were identical: **32 clean passes, 2 ADR-approved results, 8 known unapproved inconsistencies**, and no unexpected failures, unsupported required cases, or infrastructure errors. Normalization does not turn these eight inconsistencies into approvals.

All 29 approved observation/manifest files were unchanged by both ordinary runs. The additional focused guard suite contains 24 passing assertions for retained response fields, missing/incomplete evidence, failed generation, generator-side serial changes, failed post-generator reads, and subprocess/report handling.

The cross-revision command is:

```bash
BEHAVIORAL_REPORT_DIR=/tmp/sauron-followup.CV3rDR/cross-final \
  tests/behavioral/bin/compare-revisions.sh \
  0b9fa460705b928771e5b24600c1647975e8233a 345b0ab
```

That cross-revision command returned **0**. Both independently captured format-3 bundles contain the selected 14 scenarios and both required paths. The comparison reports **28/28 PASS**, with no unsupported or infrastructure results. Reference and candidate revisions are recorded in the report as `0b9fa460705b928771e5b24600c1647975e8233a` and `345b0ab0d998eff602fcf70a82e503d18db551ba`.

Local reports are retained under `tests/behavioral-reports/followup/` in this worktree, including two complete suites, the full cross-revision comparison, snapshot migration checks, and mutation reports. `guard-unit.log` records the 24 focused guard assertions.

All conclusions here are local Docker Compose verification. A hosted GitHub Actions PR run, manual dispatch without a reference, artifact upload after failure, and branch-protection setup were not attempted and are not claimed as verified.

Coverage remains limited to the current 14 scenarios. Restricted-user/RHF and authorization-denial paths, rollback and failure-step transactions, DHCP/KEA, live DNS serving, arbitrary historical schema migrations, and every intermediate database state in every multi-step workflow remain separate follow-up work. Catching a behavioral difference does not itself approve or reject an intentional application change: review is still required, and the eight known inconsistencies must not be described as accepted correctness.
