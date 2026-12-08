use starknet::ContractAddress;

#[starknet::interface]
pub trait IRace<T> {
    // First caller becomes the admin (the Bitcoin Derby server). Later calls fail.
    fn setup(ref self: T);
    // Admin mirrors an Equinal: current owner's Starknet address + stats (the NFT itself stays on Bitcoin).
    fn register_horse(
        ref self: T, horse_id: u32, owner: ContractAddress, speed: u16, stamina: u16, agility: u16,
    );
    // Admin opens a race and publishes poseidon(seed) BEFORE anyone enters (commit).
    fn open_race(ref self: T, race_id: u64, seed_commit: felt252, max_entries: u8);
    // The horse's owner enters it; lanes are given in entry order.
    fn enter(ref self: T, race_id: u64, horse_id: u32);
    // Admin reveals the seed; the contract checks it against the commit and computes the result.
    fn settle(ref self: T, race_id: u64, seed: felt252);
}

#[dojo::contract]
pub mod race {
    use core::poseidon::poseidon_hash_span;
    use derby_onchain::models::{Config, Entered, Entry, Horse, Placing, Race};
    use derby_onchain::sim;
    use dojo::event::EventStorage;
    use dojo::model::ModelStorage;
    use starknet::{ContractAddress, get_caller_address};
    use super::IRace;

    #[derive(Copy, Drop, Serde)]
    #[dojo::event]
    pub struct RaceSettled {
        #[key]
        pub race_id: u64,
        pub seed: felt252,
        pub condition: u8,
        pub hurdles: u8,
        pub winner_horse: u32,
        pub runners: u8,
    }

    #[abi(embed_v0)]
    impl RaceImpl of IRace<ContractState> {
        fn setup(ref self: ContractState) {
            let mut world = self.world_default();
            let cfg: Config = world.read_model(0_u8);
            let zero: ContractAddress = 0.try_into().unwrap();
            assert(cfg.admin == zero, 'already set up');
            world.write_model(@Config { id: 0, admin: get_caller_address() });
        }

        fn register_horse(
            ref self: ContractState,
            horse_id: u32,
            owner: ContractAddress,
            speed: u16,
            stamina: u16,
            agility: u16,
        ) {
            let mut world = self.world_default();
            self.only_admin(@world);
            assert(speed <= 1000 && stamina <= 1000 && agility <= 1000, 'stat out of range');
            world.write_model(@Horse { horse_id, owner, speed, stamina, agility });
        }

        fn open_race(ref self: ContractState, race_id: u64, seed_commit: felt252, max_entries: u8) {
            let mut world = self.world_default();
            self.only_admin(@world);
            let r: Race = world.read_model(race_id);
            assert(r.status == 0, 'race exists');
            assert(max_entries >= 2 && max_entries <= 16, 'bad field size');
            world
                .write_model(
                    @Race {
                        race_id,
                        status: 1,
                        seed_commit,
                        max_entries,
                        entries: 0,
                        condition: 0,
                        hurdles: 0,
                        winner_horse: 0,
                    },
                );
        }

        fn enter(ref self: ContractState, race_id: u64, horse_id: u32) {
            let mut world = self.world_default();
            let mut r: Race = world.read_model(race_id);
            assert(r.status == 1, 'race not open');
            assert(r.entries < r.max_entries, 'race full');
            let h: Horse = world.read_model(horse_id);
            assert(h.owner == get_caller_address(), 'not your horse');
            let e: Entered = world.read_model((race_id, horse_id));
            assert(e.lane == 0, 'already entered');
            r.entries += 1;
            world.write_model(@Entry { race_id, lane: r.entries, horse_id });
            world.write_model(@Entered { race_id, horse_id, lane: r.entries });
            world.write_model(@r);
        }

        fn settle(ref self: ContractState, race_id: u64, seed: felt252) {
            let mut world = self.world_default();
            self.only_admin(@world);
            let mut r: Race = world.read_model(race_id);
            assert(r.status == 1, 'race not open');
            assert(r.entries >= 2, 'not enough runners');
            assert(poseidon_hash_span([seed].span()) == r.seed_commit, 'seed does not match');

            let cond = sim::condition(seed, race_id);
            let hurdles = sim::hurdles(seed, race_id);
            let mut times: Array<(u8, u32)> = array![];
            let mut lane: u8 = 1;
            while lane <= r.entries {
                let e: Entry = world.read_model((race_id, lane));
                let h: Horse = world.read_model(e.horse_id);
                times
                    .append(
                        (
                            lane,
                            sim::finish_ms(
                                h.speed, h.stamina, h.agility, cond, hurdles, seed, race_id, lane,
                            ),
                        ),
                    );
                lane += 1;
            }
            let ranked = sim::rank(times.span());
            let mut place: u8 = 1;
            let mut winner: u32 = 0;
            for (l, t) in ranked {
                let e: Entry = world.read_model((race_id, l));
                if place == 1 {
                    winner = e.horse_id;
                }
                world.write_model(@Placing { race_id, place, lane: l, horse_id: e.horse_id, finish_ms: t });
                place += 1;
            }
            r.status = 2;
            r.condition = cond;
            r.hurdles = hurdles;
            r.winner_horse = winner;
            world.write_model(@r);
            world
                .emit_event(
                    @RaceSettled {
                        race_id, seed, condition: cond, hurdles, winner_horse: winner, runners: r.entries,
                    },
                );
        }
    }

    #[generate_trait]
    impl InternalImpl of InternalTrait {
        fn world_default(self: @ContractState) -> dojo::world::WorldStorage {
            self.world(@"derby")
        }
        fn only_admin(self: @ContractState, world: @dojo::world::WorldStorage) {
            let cfg: Config = world.read_model(0_u8);
            assert(cfg.admin == get_caller_address(), 'admin only');
        }
    }
}
