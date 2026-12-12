## What

<!-- What changed, in a sentence or two. -->

## Why

<!-- The reason for the change. Link the issue, for example "Closes #12". -->

## How to test

<!-- The exact commands to run and what the reviewer should see. -->

```sh
swift build
swift format lint --strict --recursive Sources Tests Package.swift
scripts/check-no-comments.sh
swift test
/usr/bin/python3 scripts/test_measure_resources.py
scripts/build-app.sh
```

## Checklist

- [ ] Build, lint and tests pass on my Mac
- [ ] No code comments: `scripts/check-no-comments.sh` passes, and any "why" went into ARCHITECTURE.md or a file in docs/decisions/
- [ ] New logic has a test
- [ ] A new file in docs/decisions/ if I made a choice someone might ask "why?" about
- [ ] Docs updated if behavior changed
