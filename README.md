# Provably-fair races on Starknet

A small, self-contained reference for building a **provably-fair, on-chain game** on Starknet with
**Cairo + [Dojo](https://dojoengine.org)** — and letting anyone re-verify every result **in their own
browser** against the chain.

It is the race engine extracted from [Bitcoin Derby](https://bitcoinderby.world), trimmed to the part
that matters for other builders: a commit–reveal seed, a deterministic simulation written once in Cairo,
and a ~250-line static HTML page that reads the events back and recomputes the whole race.

**▶ Live verifier (real races on Sepolia): https://bitcoinderby.github.io/provably-fair-races-starknet/verifier/**
— reads the on-chain events in your browser and re-runs the simulation; every finish time shows a ✓.

```
contracts/   Cairo + Dojo world: Horse/Race/Entry/Placing models, the race system, and sim.cairo
verifier/    a single static index.html that reads a world's events and re-runs sim.cairo in JS
WRITEUP.md   a step-by-step tutorial: how the pattern works and how to build it yourself
```

## The idea in one paragraph

A race result should be checkable by anyone, not just believed. So the operator **commits** to a secret
seed *before* entries open — it publishes `poseidon(seed)` on-chain, and the seed itself stays hidden.
Players enter their horses. Then the operator **reveals** the seed; the Cairo contract checks it against
the commit and runs a **fully deterministic** simulation — every "random" value is `poseidon(seed,
race_id, salt)`, nothing comes from block hashes or an oracle. The result is written to the chain as
events. Because the simulation is deterministic and the seed is now public, **anyone** can replay it:
the `verifier/` page does exactly that in the browser, and because Starknet is a validity rollup the
settlement transaction is ultimately **STARK-proven and verified on Ethereum**.

```
  commit poseidon(seed)  ──▶  entries open  ──▶  reveal seed  ──▶  Cairo re-derives + checks commit
         (on-chain)                                (on-chain)        ──▶ deterministic sim ──▶ events
                                                                          │
                                        anyone re-runs the same maths ◀───┘  (verifier/index.html)
```

Three properties fall out of this:

1. **No trusted RNG.** Randomness is `poseidon(seed, race_id, salt)` — reproducible by anyone.
2. **No front-running the seed.** The commit is published before entries; the reveal is checked against it.
3. **No trusting the operator's result.** The sim is deterministic, so the result is recomputable from public data.

## How the race is computed

All of it lives in [`contracts/src/sim.cairo`](contracts/src/sim.cairo) (~70 lines) and is mirrored exactly
in [`verifier/index.html`](verifier/index.html):

- `rand(seed, race_id, salt) = poseidon_hash_span([seed, race_id, salt])` — the one randomness primitive.
- **Track condition** `0..4` (Fast→Muddy) = `rand(…, 'condition') % 5`. It sets the speed/stamina weighting.
- **Hurdles per lane** `1..4` = `rand(…, 'hurdles') % 4 + 1`.
- **Finish time** per lane (ms, lower = faster):
  `60000 − ability·10 + hurdle_cost + luck`, where
  `ability = (speed·ws + stamina·wt)/100`, `hurdle_cost = hurdles·(400 − agility·400/1000)`,
  and `luck = rand(…, lane) % 2000`.
- **Placings** = lanes sorted by finish time (ties broken by lane).

Integer-only, no floats — so Cairo and JS agree to the millisecond.

## Run it locally

Prereqs: [Scarb + Dojo (`sozo`)](https://book.dojoengine.org/getting-started) and
[Starknet Foundry](https://foundry-rs.github.io/starknet-foundry/) (`snforge`), pinned in
[`contracts/.tool-versions`](contracts/.tool-versions).

```bash
cd contracts
sozo build
sozo test          # runs tests/test_race.cairo (determinism, commit check, access control)
```

Deploy to a local [Katana](https://book.dojoengine.org/toolchain/katana) devnet:

```bash
katana --dev --dev.no-fee          # in another terminal
sozo migrate                        # uses dojo_dev.toml
```

Deploy to **Sepolia**: edit `contracts/dojo_sepolia.toml` with your deployer account, then

```bash
# pass the key via env — never commit it
DOJO_PRIVATE_KEY=0x... sozo migrate --profile sepolia
```

## Verify a deployment in the browser

`verifier/index.html` is a single static file — open it directly, or host it anywhere (GitHub Pages, S3,
IPFS). Point it at a world by editing the `DEPLOY` block at the top, or with URL params:

```
verifier/index.html?world=0xWORLD&from=DEPLOY_BLOCK&rpc=https://your-sepolia-rpc
```

It fetches the world's events over JSON-RPC, re-derives each settled race with the same maths as
`sim.cairo`, and shows a ✓/✗ per finish time. It trusts no backend — the only thing it loads is
`starknet.js` (for Poseidon), fetched into an isolated scope so a browser wallet extension can't
interfere with it.

> The selector constants in the verifier (`SEL.*`) are derived from the Dojo namespace `derby` and the
> model names. If you rename the namespace or models, recompute them — see the comment in the file.

## A note on the lifecycle

`Race.status`: `0` none → `1` open (commit published, entries allowed) → `2` settled (seed revealed,
placings written, `RaceSettled` emitted). The contract enforces: only the admin opens/settles/registers,
the field size is 2–16, no horse enters twice, and the revealed seed must hash to the published commit.

## License

MIT — see [LICENSE](LICENSE).

This is a **testnet prototype / reference implementation**, not audited production code. The game's NFTs
("Equinals") live on Bitcoin as Ordinals; this Starknet layer mirrors a race's horses and stats so the
*result* is provably fair. Adapt the maths, models, and access control to your own game.
