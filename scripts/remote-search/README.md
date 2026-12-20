# Rehearse MCP search on loopback

This opt-in developer check creates a disposable library with fictional screen
text and a transcript. It uses Recall's keyword search, app filter and outgoing
masking. It does not record anything, open an installed app or use a model.

## Check the fixture without a server

From the repository root with Node 22, run the offline checks for the local
addresses, exchange path and npm dependency pins. No SDK installation is needed.

```sh
npm test --prefix scripts/remote-search
```

## Run both clients

Use an Apple Silicon Mac with Xcode 26 or newer, Node 22, npm and Python 3.12.
Prepare the dependencies once from the repository root. This step needs network
access.

```sh
swift package resolve --force-resolved-versions
npm ci --ignore-scripts --no-fund --no-audit --prefix scripts/remote-search
python3.12 -m venv scripts/remote-search/.proof-venv
scripts/remote-search/.proof-venv/bin/python -m pip install --only-binary=:all: mcp==1.30.0
```

Run the rehearsal explicitly from the repository root as a non-root user.

```sh
taskpolicy -b nice -n 10 /usr/bin/python3 -IB scripts/remote-search/run.py
```

The runner selects only `ProviderNeutralSearchTests/providerNeutralSearchLoop`.
It starts a temporary Streamable HTTP endpoint on an ephemeral port at
`127.0.0.1`. The TypeScript and Python SDK clients use fixed loopback callback
URLs. They inspect the redirect locally without opening a browser. The test
automatically approves generated clients and discards the grants after the run.
Do not deploy it or connect it to personal history.

The endpoint lists only `search` and accepts five generated cases. Each client
checks a visible record, masking, a hidden app, the absence of speech in screen
results and a speech request. The first run refuses speech. The second returns
the generated transcript. The clients check revocation. The TypeScript client
also checks independent access, disconnection during delivery, reapproval,
expiry and loss of the Swift backend.

A successful command exits zero and prints JSON with `passed` set to true,
both runs, cleanup status and a digest of the selected source and package
inputs. The digest does not verify installed SDK files or the toolchain.
Backend counts include empty searches and the completed search withheld on
disconnect. They count work done by Swift, not records delivered to a client.
The runner removes the exchange and scratch folders. Prepared dependencies and
the Swift build cache remain. This check cannot establish real consent, hosted
access or behavior across machines.
