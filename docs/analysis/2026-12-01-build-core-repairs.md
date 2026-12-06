# CrystalCog build reliability and core correctness repairs

**Date:** 1 December 2026. **Author:** Manus AI.

**Repository:** o9nn/crystalcog. **Baseline:** `7290efaa7f5c15c23c58cbfd432d96d6b0f09b46` on `main` [1].

**Repair branch:** `fix/build-and-core-optimizations-20261201`

The final source passes **2,688 examples, with zero failures, zero errors, and two pending examples** on Crystal 1.20.1 / Shards 0.20.0, Ubuntu 24.04 ARM64. All **23 manifest-declared targets** compile through the repaired component script. Optimized CLI, CogServer, and shell builds pass compiled CLI, shell, HTTP, telnet, and WebSocket handshake smoke checks. The pending examples need Qwen3-0.6B model weights that are not available in this environment.

## Build and CI failures repaired

The original Makefile called CMake and CTest despite the repository having no root CMake project. Its configure, build, core, component, test, install, and documentation entrypoints now use Crystal and Shards. Custom build directories use `SHARDS_BIN_PATH`; staged installs use `DESTDIR`. Existing test/install skip controls remain available. Unrelated agent, system-image, and production operations were not redesigned.

The original all-components script terminated after its first successful build because `((BUILT++))` returns a failing status when the old value is zero under `set -e`. It also hid compiler diagnostics and imposed a fixed 60-second cutoff. The replacement reads every target from `shard.yml`, keeps compiler errors visible, attempts all targets after individual failures, rejects missing output, and removes stale binaries before each attempt.

Three CI workflows now use explicit Bash pipeline failure propagation and frozen dependency installation. Lockfile-sensitive triggers and cache identity were corrected where applicable. Test-failure reporting marks the main workflow failed. The comprehensive workflow now fails for errors in any spec directory, not only selected core directories. Component builds no longer turn errors into successful `echo` commands. Shards documents frozen installs and the executable output-path environment variable. [3]

Two new deterministic shell regression scripts exercise these contracts against checked-in workflow YAML and mocked failing commands. Existing release-packaging and test-runner exit-status regressions also pass.

## Backward-query soundness repaired

`URE::BackwardChainer#do_chain` previously returned unrelated premises encountered during its backward inference-tree traversal. Its fallback could insert invented intermediate links even when the goal was unproved. The public compatibility wrapper now returns only canonical atoms produced by the existing bounded proof search and retains a summary inference-tree node.

Six new regressions cover absent goals, empty graphs, public-engine failure reporting, canonical deduction results, variable-goal matches, and incomplete conjunctions. The focused URE suite passed 108 examples; all these regressions are also included in the final full-suite result.

## Canonical database graph reconstruction implemented

SQLite, PostgreSQL, and RocksDB reloads now share a persisted-handle-to-canonical-atom reconstruction helper. It validates references, atom types, cycles, and SQL outgoing positions before inserting or merging target atoms. Descendants are reconstructed before their parents, preserving nested links, repeated/shared children, outgoing order, incoming indexes, and canonical link lookup in both fresh and populated AtomSpaces. Missing descendants cause failure instead of silently shortening links.

Graph collection and dependency ordering are iterative and bounded by the stored vertices and edges, rather than an unfolded tree or recursion depth. A regression reconstructs a 5,001-atom deeply shared DAG. Database sorting and the existing AtomSpace canonicalization costs were not benchmarked; no wall-clock speedup is claimed.

Full SQL loads read the atoms and outgoing tables using exactly two SELECT statements in one transaction. SQLite regressions verify the actual query sequence for pooled and nonpooled connections. PostgreSQL reads use a repeatable-read, read-only transaction. Individual fetches read each reachable persisted handle once. RocksDB bulk iteration is completed before parsing so a malformed record does not interrupt native iterator cleanup.

A live PostgreSQL test exposed another existing defect: PostgreSQL `REAL` values decode as `Float32`, while the reader expected `Float64`. Both shared SQL readers now accept either representation and convert to `Float64`, retaining the existing schemas and SQLite compatibility.

## Validation on the final files

The following checks completed successfully after the PostgreSQL decoding correction:

- `CRYSTAL_WORKERS=2 make test`: **2,688 examples; 0 failures; 0 errors; 2 pending**.
- The storage graph spec with a disposable PostgreSQL 16 database and native SQLite/RocksDB enabled: **18 examples; 0 failures; 0 errors**. This includes a real PostgreSQL reopen, canonical identity checks, and corrupt-cycle rejection.
- Storage graph and existing storage specs with SQLite, PostgreSQL, and RocksDB disabled: **13 examples; 0 failures; 0 errors**.
- `BUILD_DIR=... bash build_all_components.sh`: **23 built; 0 failed**.
- `make BUILD_TYPE=Release BUILD_DIR=... build-crystalcog build-cogserver build-cogshell`: all three optimized executables built.
- `BIN_DIR=... bash scripts/ci-smoke.sh`: compiled CLI/shell behavior, HTTP operations, telnet inference, and RFC 6455 WebSocket handshake passed.
- Build-entrypoint and CI-contract shell regressions, five release-packaging cases, and the test-runner exit-status regression passed.
- `actionlint` on the three edited workflows, formatting checks on the changed/new URE and storage-helper/spec files, and `git diff --check` passed.

The baseline full suite passed 2,665 examples with the same two pending model-weight tests. The increased final count reflects added regressions, not repaired baseline test failures. Existing `Time.monotonic` deprecation warnings remain. The large preexisting `storage.cr` file was not mechanically reformatted.

To rerun the optional PostgreSQL test, set `CRYSTALCOG_TEST_PG_URL` at compilation time and run `crystal spec spec/atomspace/storage_graph_spec.cr`. **Use only a disposable database:** the test replaces storage tables and deliberately corrupts graph data. Local validation used a temporary localhost cluster that was stopped and removed afterward.

## Remaining priorities and synchronization

The next source priority is graph/session-scoped PLN provenance. The audit observed inverse-link confidence rising from **0.72 to 0.9216** after recreating an engine on an unchanged graph. Engine-local provenance can treat earlier derived atoms as new asserted evidence. This needs lifecycle and invalidation semantics, not a blanket suppression of legitimate truth-value revision, and was not changed in this repair.

Database writes remain outside this reconstruction repair. SQLite/PostgreSQL/RocksDB still persist the existing simple strength/confidence representation; richer truth values and attention metadata are not newly preserved. Validation prevents corrupt stored graphs from mutating the target, but this is not a rollback transaction for arbitrary observer exceptions or concurrent target mutation. Individual RocksDB fetches also do not gain an explicit multi-read snapshot API.

At the initial validation on 1 December, the inspected GitHub Actions run did not start its jobs because the account was locked due to a billing issue. [2] That external problem is separate from the locally reproduced build-entrypoint defects. Successful source publication does not establish a remote CI result.

**Synchronization completed on 2 December 2026.** The initial `gitpat` failed GitHub authentication with HTTP 401, and its original token-replacement setting was restored after diagnosis. The user subsequently authorized `GH_PAT_BEAST`; authenticated repository/workflow access passed preflight, and the validated repair branch was pushed with its remote SHA verified. Pull request #580 is open against `main`. [4] The PR was not merged, and no remote green CI result is claimed. The original local patch/bundle package remains a historical recovery artifact from the blocked publication attempt.

## References

[1]: https://github.com/o9nn/crystalcog/tree/7290efaa7f5c15c23c58cbfd432d96d6b0f09b46 "CrystalCog inspected baseline"
[2]: https://github.com/o9nn/crystalcog/actions/runs/46560722786 "Inspected GitHub Actions run with billing-lock annotations"
[3]: https://man.archlinux.org/man/shards.1.en "Shards manual: frozen dependencies and executable output paths"
[4]: https://github.com/o9nn/crystalcog/pull/580 "CrystalCog build and core correctness repair pull request"
