#[cfg(test)]
mod tests {
    use core::poseidon::poseidon_hash_span;
    use derby_onchain::models::{Horse, Placing, Race, m_Config, m_Entered, m_Entry, m_Horse, m_Placing, m_Race};
    use derby_onchain::sim;
    use derby_onchain::systems::race::{IRaceDispatcher, IRaceDispatcherTrait, race};
    use dojo::model::ModelStorage;
    use dojo::world::{WorldStorage, WorldStorageTrait, world};
    use dojo_cairo_test::{
        ContractDef, ContractDefTrait, NamespaceDef, TestResource, WorldStorageTestTrait,
        spawn_test_world,
    };
    use starknet::ContractAddress;
    use starknet::testing::set_contract_address;

    fn admin() -> ContractAddress { 'admin'.try_into().unwrap() }
    fn alice() -> ContractAddress { 'alice'.try_into().unwrap() }
    fn bob() -> ContractAddress { 'bob'.try_into().unwrap() }
    fn carol() -> ContractAddress { 'carol'.try_into().unwrap() }

    fn namespace_def() -> NamespaceDef {
        NamespaceDef {
            namespace: "derby",
            resources: [
                TestResource::Model(m_Config::TEST_CLASS_HASH),
                TestResource::Model(m_Horse::TEST_CLASS_HASH),
                TestResource::Model(m_Race::TEST_CLASS_HASH),
                TestResource::Model(m_Entry::TEST_CLASS_HASH),
                TestResource::Model(m_Entered::TEST_CLASS_HASH),
                TestResource::Model(m_Placing::TEST_CLASS_HASH),
                TestResource::Event(race::e_RaceSettled::TEST_CLASS_HASH),
                TestResource::Contract(race::TEST_CLASS_HASH),
            ]
                .span(),
        }
    }

    fn contract_defs() -> Span<ContractDef> {
        [
            ContractDefTrait::new(@"derby", @"race")
                .with_writer_of([dojo::utils::bytearray_hash(@"derby")].span())
        ]
            .span()
    }

    // world + race system with admin set and three horses: 1 (alice, strong), 2 (bob, average), 3 (carol, weak)
    fn setup_world() -> (WorldStorage, IRaceDispatcher) {
        let mut world = spawn_test_world(world::TEST_CLASS_HASH, [namespace_def()].span());
        world.sync_perms_and_inits(contract_defs());
        let (contract_address, _) = world.dns(@"race").unwrap();
        let sys = IRaceDispatcher { contract_address };
        set_contract_address(admin());
        sys.setup();
        sys.register_horse(1, alice(), 950, 900, 900);
        sys.register_horse(2, bob(), 500, 500, 500);
        sys.register_horse(3, carol(), 100, 100, 100);
        (world, sys)
    }

    const SEED: felt252 = 'derby-seed-2030';

    fn open_and_fill(sys: IRaceDispatcher, race_id: u64, seed: felt252) {
        set_contract_address(admin());
        sys.open_race(race_id, poseidon_hash_span([seed].span()), 8);
        set_contract_address(alice());
        sys.enter(race_id, 1);
        set_contract_address(bob());
        sys.enter(race_id, 2);
        set_contract_address(carol());
        sys.enter(race_id, 3);
    }

    #[test]
    #[available_gas(300000000)]
    fn test_full_race() {
        let (world, sys) = setup_world();
        open_and_fill(sys, 2030, SEED);
        set_contract_address(admin());
        sys.settle(2030, SEED);

        let r: Race = world.read_model(2030_u64);
        assert(r.status == 2, 'not settled');
        assert(r.entries == 3, 'entries');
        assert(r.condition < 5, 'condition');
        assert(r.hurdles >= 1 && r.hurdles <= 4, 'hurdles');
        let p1: Placing = world.read_model((2030_u64, 1_u8));
        let p2: Placing = world.read_model((2030_u64, 2_u8));
        let p3: Placing = world.read_model((2030_u64, 3_u8));
        assert(p1.finish_ms <= p2.finish_ms && p2.finish_ms <= p3.finish_ms, 'placings not sorted');
        assert(r.winner_horse == p1.horse_id, 'winner mismatch');
        // anyone can recompute the winner's time from the public seed and stats
        let h: Horse = world.read_model(p1.horse_id);
        let again = sim::finish_ms(h.speed, h.stamina, h.agility, r.condition, r.hurdles, SEED, 2030, p1.lane);
        assert(again == p1.finish_ms, 'not reproducible');
    }

    #[test]
    #[available_gas(300000000)]
    #[should_panic(expected: ('seed does not match', 'ENTRYPOINT_FAILED'))]
    fn test_wrong_seed_rejected() {
        let (_, sys) = setup_world();
        open_and_fill(sys, 1, SEED);
        set_contract_address(admin());
        sys.settle(1, 'some-other-seed');
    }

    #[test]
    #[available_gas(300000000)]
    #[should_panic(expected: ('not your horse', 'ENTRYPOINT_FAILED'))]
    fn test_cannot_enter_someone_elses_horse() {
        let (_, sys) = setup_world();
        set_contract_address(admin());
        sys.open_race(7, poseidon_hash_span([SEED].span()), 8);
        set_contract_address(bob());
        sys.enter(7, 1); // horse 1 belongs to alice
    }

    #[test]
    #[available_gas(300000000)]
    #[should_panic(expected: ('already entered', 'ENTRYPOINT_FAILED'))]
    fn test_no_double_entry() {
        let (_, sys) = setup_world();
        set_contract_address(admin());
        sys.open_race(8, poseidon_hash_span([SEED].span()), 8);
        set_contract_address(alice());
        sys.enter(8, 1);
        sys.enter(8, 1);
    }

    #[test]
    #[available_gas(300000000)]
    #[should_panic(expected: ('admin only', 'ENTRYPOINT_FAILED'))]
    fn test_only_admin_registers_horses() {
        let (_, sys) = setup_world();
        set_contract_address(bob());
        sys.register_horse(99, bob(), 1000, 1000, 1000);
    }

    // Over many seeds the strongest horse should win most races, but not all of them (luck + conditions matter).
    #[test]
    fn test_stronger_horse_usually_wins() {
        let mut strong_wins: u32 = 0;
        let mut i: u64 = 0;
        while i < 100 {
            let seed: felt252 = (i + 1000).into();
            let c = sim::condition(seed, i);
            let h = sim::hurdles(seed, i);
            let a = sim::finish_ms(700, 650, 600, c, h, seed, i, 1);
            let b = sim::finish_ms(620, 640, 650, c, h, seed, i, 2);
            if a < b {
                strong_wins += 1;
            }
            i += 1;
        }
        assert(strong_wins > 50, 'strong horse should lead');
        assert(strong_wins < 100, 'luck should matter');
    }
}
