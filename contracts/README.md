# contracts — Cairo + Dojo race world

```
src/
  lib.cairo            module layout
  models.cairo         Config, Horse, Race, Entry, Entered, Placing (Dojo models)
  sim.cairo            the deterministic race maths (the part you re-verify)
  systems/race.cairo   the race system: setup / register_horse / open_race / enter / settle
  tests/test_race.cairo  snforge tests
```

## Build & test

```bash
scarb --version          # toolchain pinned in .tool-versions
sozo build
sozo test
```

## The flow (systems/race.cairo)

| fn | who | what |
|----|-----|------|
| `setup()` | first caller → becomes admin | one-time; sets the operator key |
| `register_horse(id, owner, speed, stamina, agility)` | admin | mirror an off-chain asset + its stats (0..1000) |
| `open_race(race_id, seed_commit, max_entries)` | admin | publish `poseidon(seed)` **before** entries (commit) |
| `enter(race_id, horse_id)` | horse owner | take a lane in entry order |
| `settle(race_id, seed)` | admin | reveal seed, assert it hashes to the commit, run `sim`, write `Placing`s, emit `RaceSettled` |

`settle` recomputes condition/hurdles/finish times with `sim.cairo` and sorts the field — so the chain
itself is just running the same function the browser verifier runs.

## Models (models.cairo)

- **Config** `{ id:0, admin }` — the operator key.
- **Horse** `{ horse_id, owner, speed, stamina, agility }`.
- **Race** `{ race_id, status, seed_commit, max_entries, entries, condition, hurdles, winner_horse }`.
- **Entry** `{ race_id, lane → horse_id }` and **Entered** `{ race_id, horse_id → lane }` (double-entry guard).
- **Placing** `{ race_id, place → lane, horse_id, finish_ms }` — the result.

## Deploy

- **Local:** `dojo_dev.toml` (Katana default account, safe to commit).
- **Sepolia:** `dojo_sepolia.toml` — set your `account_address`, pass the key at runtime:
  `DOJO_PRIVATE_KEY=0x... sozo migrate --profile sepolia`. **Never commit a private key.**

After migrating, note the printed **world address** and its **deployment block** — feed both to
`../verifier/index.html` (`?world=…&from=…`).
