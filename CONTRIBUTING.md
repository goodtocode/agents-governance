# Contributing

## .NET support policy

- `.NET 11` is the primary/current development and validation target.
- Libraries publish compatibility assets for the current .NET release plus the two previous LTS releases supported by this policy. Today that is `net11.0`, `net10.0`, and `net8.0`.
- When the current .NET release is LTS, publish only the current LTS and the previous LTS.
- When support rolls forward, retire the oldest TFM in the next major package release after consumer-impact review and CI consumer validation.
- `net8.0` is retained as legacy LTS compatibility; it is no longer Microsoft-serviced, so new applications must not deploy on .NET 8.
- Package dependency groups are aligned to each TFM's Microsoft major version. Net10/Net8 consumers are never required to absorb .NET 11 dependencies merely because the package author develops with the current SDK.

1. Open an issue describing the behavior, compatibility concern, or package problem.
2. Keep public API changes additive unless a maintainer-approved major release is planned.
3. Preserve the package contract for `net8.0`, `net10.0`, and `net11.0`.
4. Add or update focused tests for behavior changes.
5. Run the commands in [README.md](README.md#development) before requesting review.

Do not change package version properties. Release automation owns package versions. Dependency updates must retain a usable dependency set for each shipped target framework; review Microsoft/System major updates per TFM rather than applying one global major version.

Use deterministic tests, avoid unrelated refactors, and update durable documentation in the same change.
