use std::collections::BTreeMap;

use forkhand_engine::{Action, Event, Next, Pack, Reading, Refused, State, Why};

fn care() -> Pack {
    Pack::parse(include_str!("../packs/product-care.toml")).unwrap()
}

fn bets() -> Pack {
    Pack::parse(include_str!("../packs/idea-bets.toml")).unwrap()
}

fn created(item: &str, fields: &[(&str, &str)]) -> Event {
    let fields: BTreeMap<_, _> = fields
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    Event::Created {
        item: item.into(),
        title: item.into(),
        fields,
        day: 1,
    }
}

fn measured(item: &str, reading: Reading) -> Event {
    Event::Measured {
        item: item.into(),
        reading,
    }
}

fn changed(path: &str) -> Event {
    Event::Changed {
        item: "a".into(),
        paths: vec![path.into()],
    }
}

fn reserve(item: &str, cents: u64, day: u32) -> Event {
    Event::Reserved {
        item: item.into(),
        cents,
        day,
    }
}

/// A change that has reached the Verify stage.
fn at_verify(pack: &Pack) -> State {
    let journal = [
        created("a", &[]),
        measured("a", Reading::Count(1)),
        measured("a", Reading::Count(3)),
    ];
    State::replay(pack, &journal).unwrap()
}

#[test]
fn a_misspelled_key_is_an_error_not_a_missing_rule() {
    let text = include_str!("../packs/product-care.toml");
    assert!(Pack::parse(&text.replace("[[gates]]", "[[gate]]")).is_err());
    assert!(Pack::parse(&text.replace("tries = 3", "trys = 3")).is_err());
    assert!(Pack::parse(
        &text.replace("kind = \"exit_zero\", command", "kind = \"exit_zero\", cmd")
    )
    .is_err());
}

#[test]
fn only_a_passing_measurement_moves_an_item_on() {
    let pack = care();
    let mut state = at_verify(&pack);
    state
        .apply(&pack, &measured("a", Reading::ExitCode(1)))
        .unwrap();
    assert_eq!(state.next(&pack, "a", 1), Ok(Next::Run { stage: "Verify" }));
    assert_eq!(
        state.apply(&pack, &measured("a", Reading::Count(9))),
        Err(Refused::WrongReading)
    );
    state
        .apply(&pack, &measured("a", Reading::ExitCode(0)))
        .unwrap();
    // Ship publishes outside the machine, so the pack asks on the way in.
    let why = Why::Action(Action::PublicPost);
    assert_eq!(state.next(&pack, "a", 1), Ok(Next::Ask(why.clone())));
    state
        .apply(
            &pack,
            &Event::Approved {
                item: "a".into(),
                why,
            },
        )
        .unwrap();
    assert_eq!(state.next(&pack, "a", 1), Ok(Next::Run { stage: "Ship" }));
}

#[test]
fn failing_every_try_asks_a_person() {
    let pack = care();
    let mut state = at_verify(&pack);
    for _ in 0..3 {
        state
            .apply(&pack, &measured("a", Reading::ExitCode(1)))
            .unwrap();
    }
    assert_eq!(state.next(&pack, "a", 1), Ok(Next::Ask(Why::OutOfTries)));
    assert_eq!(
        state.apply(&pack, &measured("a", Reading::ExitCode(0))),
        Err(Refused::Waiting)
    );
}

#[test]
fn a_gate_holds_the_item_and_returns_after_a_new_change() {
    let pack = care();
    let mut state = at_verify(&pack);
    let why = Why::Gate("Touches money or sign-in".into());
    state.apply(&pack, &changed("billing/webhook.ts")).unwrap();
    assert_eq!(
        state.apply(&pack, &measured("a", Reading::ExitCode(0))),
        Err(Refused::Waiting)
    );
    assert_eq!(
        state.apply(&pack, &reserve("a", 10, 1)),
        Err(Refused::Waiting)
    );
    state
        .apply(
            &pack,
            &Event::Approved {
                item: "a".into(),
                why: why.clone(),
            },
        )
        .unwrap();
    state.apply(&pack, &changed("billing/webhook.ts")).unwrap();
    assert_eq!(state.next(&pack, "a", 1), Ok(Next::Ask(why)));
}

#[test]
fn spending_and_posting_ask_in_every_pack() {
    for action in [
        Action::Spend,
        Action::PublicPost,
        Action::Legal,
        Action::Identity,
        Action::Irreversible,
    ] {
        for (pack, fields) in [(care(), vec![]), (bets(), vec![("channel", "a forum")])] {
            let journal = [
                created("a", &fields),
                Event::Wants {
                    item: "a".into(),
                    action,
                },
            ];
            let state = State::replay(&pack, &journal).unwrap();
            assert_eq!(
                state.next(&pack, "a", 1),
                Ok(Next::Ask(Why::Action(action)))
            );
        }
    }
}

#[test]
fn reservations_cannot_overshoot_the_day() {
    let pack = care();
    let mut state = State::default();
    for n in 0..7 {
        state.apply(&pack, &created(&n.to_string(), &[])).unwrap();
    }
    for n in 0..6 {
        state
            .apply(&pack, &reserve(&n.to_string(), 150, 1))
            .unwrap();
    }
    assert_eq!(
        state.apply(&pack, &reserve("6", 150, 1)),
        Err(Refused::Budget("day"))
    );
    // Settling under the reservation gives the difference back.
    state
        .apply(
            &pack,
            &Event::Settled {
                item: "0".into(),
                reserved: 150,
                actual: 20,
                day: 1,
            },
        )
        .unwrap();
    assert_eq!(state.days[&1], 770);
    state.apply(&pack, &reserve("6", 150, 1)).unwrap();
}

#[test]
fn a_bet_needs_a_channel_and_stops_spending_when_it_expires() {
    let pack = bets();
    let mut state = State::default();
    assert_eq!(
        state.apply(&pack, &created("a", &[])),
        Err(Refused::Missing("channel".into()))
    );
    state
        .apply(&pack, &created("a", &[("channel", "a forum")]))
        .unwrap();
    assert_eq!(
        state.next(&pack, "a", 15),
        Ok(Next::Run { stage: "Problem" })
    );
    assert_eq!(state.next(&pack, "a", 16), Ok(Next::Expired));
    assert_eq!(
        state.apply(&pack, &reserve("a", 10, 16)),
        Err(Refused::Expired)
    );
}

#[test]
fn a_climbing_count_does_not_use_up_tries() {
    let pack = bets();
    let mut state = State::replay(&pack, &[created("a", &[("channel", "a forum")])]).unwrap();
    for n in 0..5 {
        state
            .apply(&pack, &measured("a", Reading::Count(n)))
            .unwrap();
    }
    assert_eq!(
        state.next(&pack, "a", 2),
        Ok(Next::Run { stage: "Problem" })
    );
}

#[test]
fn a_journal_survives_being_written_and_read_back() {
    let pack = care();
    let journal = vec![
        created("a", &[]),
        reserve("a", 100, 1),
        Event::Settled {
            item: "a".into(),
            reserved: 100,
            actual: 40,
            day: 1,
        },
        measured("a", Reading::Count(1)),
        Event::Stopped {
            item: "a".into(),
            reason: "Not worth it".into(),
        },
    ];
    let text = serde_json::to_string(&journal).unwrap();
    let read: Vec<Event> = serde_json::from_str(&text).unwrap();
    assert_eq!(State::replay(&pack, &read), State::replay(&pack, &journal));
    assert_eq!(
        State::replay(&pack, &read).unwrap().next(&pack, "a", 1),
        Ok(Next::Stopped)
    );
}
