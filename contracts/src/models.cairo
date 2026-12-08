use starknet::ContractAddress;

// Who may register horses and run races (the Bitcoin Derby server key).
#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Config {
    #[key]
    pub id: u8, // always 0
    pub admin: ContractAddress,
}

// An Equinal mirrored on Starknet. The real NFT stays on Bitcoin (Ordinals); the server attests the
// current owner's Starknet address and the horse's stats.
#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Horse {
    #[key]
    pub horse_id: u32,
    pub owner: ContractAddress,
    pub speed: u16, // 0..1000
    pub stamina: u16,
    pub agility: u16,
}

// status: 0 = none, 1 = open for entries, 2 = settled
#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Race {
    #[key]
    pub race_id: u64,
    pub status: u8,
    pub seed_commit: felt252, // poseidon(seed) published BEFORE entries
    pub max_entries: u8,
    pub entries: u8,
    pub condition: u8, // 0 Fast .. 4 Muddy, revealed at settlement
    pub hurdles: u8,
    pub winner_horse: u32,
}

#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Entry {
    #[key]
    pub race_id: u64,
    #[key]
    pub lane: u8, // 1..max_entries
    pub horse_id: u32,
}

// Guards against entering the same horse twice in one race.
#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Entered {
    #[key]
    pub race_id: u64,
    #[key]
    pub horse_id: u32,
    pub lane: u8,
}

#[derive(Copy, Drop, Serde, Debug)]
#[dojo::model]
pub struct Placing {
    #[key]
    pub race_id: u64,
    #[key]
    pub place: u8, // 1 = winner
    pub lane: u8,
    pub horse_id: u32,
    pub finish_ms: u32,
}
