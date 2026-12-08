# How to build a provably-fair on-chain game on Starknet

*A walk-through of the commit → reveal → re-verify pattern, using a horse race as the example. Cairo +
Dojo on the contract side, ~250 lines of static HTML on the verification side. Everything here is in this
repo and runs on Sepolia.*

---

## The problem with "random" in games

Every game with stakes has the same trust question: **how do I know the result wasn't rigged?** A casino
RNG, a loot-box drop, a race outcome — the player has to take the operator's word for it. Moving the game
"on-chain" doesn't automatically fix this. If the contract pulls randomness from a block hash, a validator
can influence it; if it calls an oracle, you've moved the trust, not removed it; and if the operator just
writes a result, nothing stops them writing a different one.

The property we actually want is stronger than "random": it's **recomputable**. Anyone, with only public
data, should be able to reproduce the exact result and confirm it. If they can, the operator can't cheat
without being caught — and they don't have to trust anyone to know it.

This is the **commit–reveal + deterministic simulation** pattern. Starknet makes it especially clean,
because the same settlement is ultimately **STARK-proven and verified on Ethereum L1** — so "the chain ran
this function" is itself a provable fact, not an assertion.

---

## The shape of it

```
1. COMMIT   operator publishes poseidon(seed) on-chain        ── seed itself stays secret
2. ENTER    players enter; lanes assigned in order            ── seed can't be chosen to suit entries
3. REVEAL   operator submits seed; contract checks it hashes  ── can't swap the seed after the fact
            back to the commit, then runs the simulation
4. VERIFY   anyone replays the deterministic sim from the     ── result is recomputable from public data
            now-public seed and checks every placing
```

The two hard requirements that make it work:

- **The seed is committed before entries and checked on reveal.** `open_race` stores `poseidon(seed)`;
  `settle` asserts `poseidon(revealed_seed) == stored_commit`. The operator picks the seed in advance and
  is bound to it — they can't see the field and then choose a seed that makes their own horse win, and
  they can't substitute a different seed at reveal time.
- **The simulation is fully deterministic.** Every "random" draw is `poseidon(seed, race_id, salt)`.
  No block hash, no timestamp, no oracle. Same inputs → same output, on-chain and in any re-run.

---

## Step 1 — Model the world (Dojo)

[Dojo](https://dojoengine.org) is an ECS-style framework for Starknet: you declare **models** (structs
with `#[key]` fields, stored in a shared *world* contract) and **systems** (contracts that read and write
them). The nice part for us is that **every model write is emitted as an event**, so an indexer — or a
plain web page — can reconstruct full state from the event log. That's what makes browser verification
possible without any backend.

```cairo
#[dojo::model]
pub struct Race {
    #[key] pub race_id: u64,
    pub status: u8,            // 0 none, 1 open, 2 settled
    pub seed_commit: felt252,  // poseidon(seed), published BEFORE entries
    pub max_entries: u8,
    pub entries: u8,
    pub condition: u8,         // revealed at settlement
    pub hurdles: u8,
    pub winner_horse: u32,
}

#[dojo::model]
pub struct Placing {
    #[key] pub race_id: u64,
    #[key] pub place: u8,      // 1 = winner
    pub lane: u8,
    pub horse_id: u32,
    pub finish_ms: u32,
}
```

(Full set in [`contracts/src/models.cairo`](contracts/src/models.cairo): `Config`, `Horse`, `Race`,
`Entry`, `Entered`, `Placing`.)

---

## Step 2 — Write the simulation once, in Cairo

This is the heart of it. The entire result is a pure function of `(seed, race_id, entries)`. Keep it
**integer-only** — no fixed-point, no floats — so it reproduces bit-for-bit in JavaScript later.

```cairo
use core::poseidon::poseidon_hash_span;

pub fn rand(seed: felt252, race_id: u64, salt: felt252) -> u256 {
    poseidon_hash_span([seed, race_id.into(), salt].span()).into()
}

pub fn condition(seed: felt252, race_id: u64) -> u8 {         // 0 Fast .. 4 Muddy
    (rand(seed, race_id, 'condition') % 5).try_into().unwrap()
}

pub fn finish_ms(speed: u16, stamina: u16, agility: u16, cond: u8, hurdles: u8,
                 seed: felt252, race_id: u64, lane: u8) -> u32 {
    let (ws, wt) = weights(cond);                            // firm ground favours speed, mud stamina
    let ability: u32 = (speed.into()*ws + stamina.into()*wt) / 100;        // 0..1000
    let hurdle_cost: u32 = hurdles.into() * (400 - (agility.into()*400)/1000);
    let luck: u32 = (rand(seed, race_id, lane.into()) % 2000).try_into().unwrap();
    60000 - ability*10 + hurdle_cost + luck                  // ms, lower = faster
}
```

A short-string salt (`'condition'`, `'hurdles'`) and the lane index give each draw its own independent
value from the one seed. The design choices — condition changes the speed/stamina weighting, every hurdle
rewards agility, a bounded luck term so the strong horse *usually* but not *always* wins — are game design;
the *pattern* is "every random quantity is a salted Poseidon hash of the seed."

Settlement just runs it and records the output ([`systems/race.cairo`](contracts/src/systems/race.cairo)):

```cairo
fn settle(ref self: ContractState, race_id: u64, seed: felt252) {
    // ... admin only, race open, >= 2 runners ...
    assert(poseidon_hash_span([seed].span()) == r.seed_commit, 'seed does not match');  // <-- the reveal check
    let cond = sim::condition(seed, race_id);
    let hurdles = sim::hurdles(seed, race_id);
    // compute finish_ms per lane, sim::rank() to sort, write Placing models, emit RaceSettled
}
```

Note what the contract is *not* doing: it isn't the source of truth you must trust. It's running a public
function on public inputs. The chain's job is to bind the operator to the commit and to make the execution
provable — not to be believed.

---

## Step 3 — Test that it's deterministic *and* fair

Two kinds of test matter here. One: the result is **reproducible** — recomputing a winner's time off-chain
gives the same milliseconds. Two: the game is **fair but not rigid** — over many seeds the stronger horse
wins most races but not all (luck and track condition have to matter, or it isn't a game).

```cairo
// from tests/test_race.cairo
let again = sim::finish_ms(h.speed, h.stamina, h.agility, r.condition, r.hurdles, SEED, 2030, p1.lane);
assert(again == p1.finish_ms, 'not reproducible');          // determinism

// over 100 seeds, a stronger horse should lead > 50 but < 100 times
assert(strong_wins > 50, 'strong horse should lead');
assert(strong_wins < 100, 'luck should matter');
```

Plus the usual guards: wrong seed rejected, can't enter someone else's horse, no double entry, admin-only
mutations. `sozo test` runs them all.

---

## Step 4 — Re-verify in the browser, trusting nothing

Because every model write is an event, a static HTML page can reconstruct the whole race from a Starknet
node and **re-run the simulation in JavaScript**. No server, no API — the page is the proof.

Read the events with `starknet_getEvents` (paginated), decode Dojo's `[keys_len, …keys, values_len,
…values]` layout, then recompute — the JS mirrors `sim.cairo` line for line:

```js
const P = arr => BigInt(hash.computePoseidonHashOnElements(arr.map(BigInt)));  // Poseidon, from starknet.js
function recompute(seed, raceId, runners) {
  const rand    = salt => P([seed, raceId, salt]);
  const cond    = Number(rand(encodeShortString('condition')) % 5n);
  const hurdles = Number(rand(encodeShortString('hurdles'))   % 4n) + 1;
  const [ws, wt] = WEIGHTS[cond];
  const times = runners.map(r => {
    const ability = Math.floor((r.speed*ws + r.stamina*wt) / 100);
    const cost    = hurdles * (400 - Math.floor(r.agility*400/1000));
    const luck    = Number(rand(BigInt(r.lane)) % 2000n);
    return { lane: r.lane, horse_id: r.horse_id, ms: 60000 - ability*10 + cost + luck };
  });
  return times.sort((a, b) => a.ms - b.ms || a.lane - b.lane);
}
```

The page then shows, per race:

1. **Commit check** — `poseidon(revealedSeed)` equals the fingerprint published before entries.
2. **Condition & hurdles** — recomputed values match what's on chain.
3. **Every finish time** — the JS `ms` equals the `Placing.finish_ms` on chain, lane by lane.

If all three hold, the result is genuine — and the visitor confirmed it with their own machine.

### The one real gotcha: wallet extensions

`starknet.js` is normally used as `window.starknet`. But a browser wallet extension (ArgentX, Braavos)
**also** injects `window.starknet` — and that collision can break the page outright (it did, for us).
The fix is to load the library into an **isolated scope** so nothing global can clobber it:

```js
const src = await (await fetch('https://cdn.jsdelivr.net/npm/starknet@6.11.0/dist/index.global.js')).text();
const starknet = new Function(src + '\n;return starknet;')();   // captured locally, immune to the wallet
const { hash, shortString } = starknet;
```

A verifier that only needs Poseidon and short-string helpers never has to touch the injected provider at
all — so don't.

---

## Why Starknet specifically

- **Poseidon is a first-class, cheap builtin.** The randomness primitive is native to the VM and trivial
  to reproduce in JS — you're not bolting on a hash the chain is expensive at.
- **Validity-proven settlement.** Once the settlement tx is `ACCEPTED_ON_L1`, a STARK proof that this exact
  execution happened has been verified on Ethereum. "The contract ran the fair function" becomes a
  mathematical fact, not a claim — the strongest possible backstop under the browser re-check.
- **Dojo gives you the event log for free.** Every state change is queryable, so client-side verification
  needs no custom indexer — a static file is enough.
- **Account abstraction** (session keys, paymasters) lets you take the wallet friction out of *entering* a
  race without touching the fairness guarantee, which lives entirely in the seed and the sim.

---

## Adapting it to your game

The pattern is game-agnostic. To reuse it:

1. Replace `Horse`/`Race` with your own models; keep `seed_commit` on whatever unit you settle.
2. Rewrite `sim.cairo` as *your* game's logic — the only rules are **pure** and **integer-only**.
3. Keep `open_race` (commit) and `settle` (reveal + `assert poseidon(seed) == commit`) as-is in spirit.
4. Port your `sim` to JS in the verifier and recompute the Dojo model selectors for your namespace/names.

That's the whole trick: **write the rules once as a deterministic function, commit to the randomness before
anyone can react to it, and let the result be recomputed from public data.** Trust drops out of the loop.

---

*Reference implementation and a live Sepolia verifier are in this repo. MIT-licensed — take it and build.*
