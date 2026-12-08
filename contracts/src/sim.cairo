// Deterministic race simulation. Everything random comes from the revealed seed, so anyone can recompute a race
// from (seed, race_id, entries) and check the published placings. Mirrors the game's TrackScore idea:
// track condition changes how much speed vs stamina matters, and every hurdle rewards agility.
use core::poseidon::poseidon_hash_span;

pub const CONDITIONS: u8 = 5; // 0 Fast, 1 Good, 2 Soft, 3 Heavy, 4 Muddy

pub fn rand(seed: felt252, race_id: u64, salt: felt252) -> u256 {
    let h = poseidon_hash_span([seed, race_id.into(), salt].span());
    h.into()
}

pub fn condition(seed: felt252, race_id: u64) -> u8 {
    let r: u256 = rand(seed, race_id, 'condition') % CONDITIONS.into();
    r.try_into().unwrap()
}

// 1..4 hurdles per lane, same count for everyone (like HurdleSpawner.HurdlesPerLane)
pub fn hurdles(seed: felt252, race_id: u64) -> u8 {
    let r: u256 = rand(seed, race_id, 'hurdles') % 4;
    let h: u8 = r.try_into().unwrap();
    h + 1
}

// (speed weight, stamina weight) in percent for each condition: firm ground favours speed, mud favours stamina.
pub fn weights(cond: u8) -> (u32, u32) {
    if cond == 0 {
        (70, 30)
    } else if cond == 1 {
        (60, 40)
    } else if cond == 2 {
        (50, 50)
    } else if cond == 3 {
        (40, 60)
    } else {
        (30, 70)
    }
}

// Finish time in milliseconds (lower = faster). Base 60 s, minus up to ~10 s for ability, plus up to 2 s of luck.
pub fn finish_ms(
    speed: u16, stamina: u16, agility: u16, cond: u8, hurdles: u8, seed: felt252, race_id: u64, lane: u8,
) -> u32 {
    let (ws, wt) = weights(cond);
    let s: u32 = speed.into();
    let t: u32 = stamina.into();
    let a: u32 = agility.into();
    let h: u32 = hurdles.into();
    // ability 0..~1000 from speed/stamina, agility bonus per hurdle (each hurdle costs up to 400 ms, agility saves it)
    let ability: u32 = (s * ws + t * wt) / 100; // 0..1000
    let hurdle_cost: u32 = h * (400 - (a * 400) / 1000); // 0..1600
    let luck: u256 = rand(seed, race_id, lane.into()) % 2000;
    let luck32: u32 = luck.try_into().unwrap();
    60000 - ability * 10 + hurdle_cost + luck32
}

// Sort lanes by finish time (insertion sort; fields are at most a few dozen runners).
pub fn rank(times: Span<(u8, u32)>) -> Array<(u8, u32)> {
    let mut out: Array<(u8, u32)> = array![];
    let n = times.len();
    let mut used: Array<bool> = array![];
    let mut k = 0;
    while k < n {
        used.append(false);
        k += 1;
    }
    let mut placed = 0;
    let mut used_span = used.span();
    while placed < n {
        let mut best_i: u32 = n;
        let mut best_t: u32 = 0xffffffff;
        let mut best_lane: u8 = 0;
        let mut i = 0;
        while i < n {
            let (lane, t) = *times.at(i);
            if !*used_span.at(i) && (t < best_t || (t == best_t && lane < best_lane)) {
                best_i = i;
                best_t = t;
                best_lane = lane;
            }
            i += 1;
        }
        out.append((best_lane, best_t));
        // mark best_i used (rebuild the flags span; Cairo arrays are append-only)
        let mut next: Array<bool> = array![];
        let mut j = 0;
        while j < n {
            next.append(if j == best_i {
                true
            } else {
                *used_span.at(j)
            });
            j += 1;
        }
        used_span = next.span();
        placed += 1;
    }
    out
}
