# Keep signed updates on one schema

Sparkle installs a signed release without a person at the keyboard once they opt in. People skip releases, so any published release can replace any older one. Recall migrates its database on first open. An unattended jump across schemas would run a migration nobody attended, and could leave a person unable to go back to the build they had.

## Decision

- Every signed release ships schema 10, the current schema. `scripts/distribute.py` refuses any other `RecallSchemaVersion` in `preflight`, `release` and `verify`, and `release.json` must say schema 10.
- `release` needs `--previous` with the last published release. The new release must keep its team, designated requirement and schema, and raise both its build and its version. `--first-release` is the only way to skip `--previous`, and it skips nothing else.
- `make-appcast.sh` needs the same choice. It runs `distribute.py sequence` on the release folder before Sparkle runs. `appcast.mjs` checks that the archived app has schema 10 and the build and version from `release.json`.

## Consequences

- A schema change cannot reach the signed feed until a reviewed update migration replaces these checks. Attended schema upgrades through `scripts/install.sh --attended-upgrade` are unchanged.
- Source, ad hoc and verification builds are unchanged.
- `--previous` reads the earlier release's `release.json` only. It does not download or verify the earlier archives.
