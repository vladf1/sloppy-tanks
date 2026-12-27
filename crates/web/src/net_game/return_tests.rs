//! A room page's returns: a full state of the round on screen keeps its views, and a
//! new round, a restarted server or a first state builds them. The page plays an
//! in-memory room on a device that draws nothing.
//!
//! ```sh
//! cargo test -p sloppy-web --features stub-gpu --lib return_tests
//! ```

use std::future::Future;
use std::task::{Context, Poll, Waker};

use sloppy_core::net::match_host::{HostEvent, MatchHost, MatchHostOptions};
use sloppy_core::net::player_names::NameRule;
use sloppy_core::net::protocol::Message;
use sloppy_core::sim::difficulty::Difficulty;
use sloppy_core::sim::map_options::MapId;
use sloppy_render::gpu::{InstanceId, RenderTarget};
use sloppy_render::presentation::input::slot;

use super::*;

const FRAME_MS: f64 = 1000.0 / 60.0;
/// Far more messages back and forth, or arena build steps, than one moment takes.
const MOST_ROUNDS: usize = 1000;

fn ready<T>(future: impl Future<Output = T>) -> T {
    let mut future = std::pin::pin!(future);
    match future
        .as_mut()
        .poll(&mut Context::from_waker(Waker::noop()))
    {
        Poll::Ready(value) => value,
        Poll::Pending => panic!("the stub device answers at once"),
    }
}

fn host(room_epoch: &str) -> MatchHost {
    let mut token = 0;
    MatchHost::new(MatchHostOptions {
        room_epoch: room_epoch.into(),
        now_ms: 0,
        token: Box::new(move || {
            token += 1;
            format!("credential-{token:020}")
        }),
        seed: 4242,
        content_version: None,
        names: NameRule::Typed,
    })
}

/// Run `test` with room on the stack: a debug build passes a page's views and a room's
/// world by value while it makes them.
fn on_a_deep_stack(test: fn()) {
    let thread = std::thread::Builder::new().stack_size(32 << 20);
    let run = thread.spawn(test).expect("a thread").join();
    if let Err(panic) = run {
        std::panic::resume_unwind(panic);
    }
}

/// One page in one room, on one clock.
struct Room {
    host: MatchHost,
    page: NetGame,
    now: f64,
    /// The page's open socket; the host's connection has the same number.
    socket: Option<u32>,
    /// Full states drawn.
    shown: usize,
    /// The page was told that its room is over.
    ended: bool,
}

impl Room {
    /// A page driving its tank in the first battle of a room it created on `map`.
    fn new(map: MapId) -> Self {
        let config = NetConfig {
            server: "ws://127.0.0.1:8787/".into(),
            room: "ABCDEFGH".into(),
            ..NetConfig::default()
        };
        let view = ViewConfig {
            seed: Some(7.0),
            ..ViewConfig::default()
        };
        let target = RenderTarget::stub(640, 400);
        let page = ready(NetGame::create_with(target, view, config));
        let mut room = Self {
            host: host("epoch-1"),
            page: page.unwrap_or_else(|_| panic!("a page")),
            now: 0.0,
            socket: None,
            shown: 0,
            ended: false,
        };
        let choice = JoinChoice {
            name: "alice".into(),
            kind: VehicleKind::Balanced,
            team: None,
            create: Some(RoomSettings {
                map_mode: map,
                difficulty: Difficulty::Normal,
                humans_only: false,
                round_minutes: 5,
            }),
            existing_room: None,
            bot: false,
        };
        room.page.join(choice, 0.0);
        room.run(1500.0);
        assert_eq!(room.shown, 1, "the first full state is drawn");
        room
    }

    fn run(&mut self, ms: f64) {
        let end = self.now + ms;
        while self.now < end {
            self.now += FRAME_MS;
            self.exchange();
            self.host.advance(self.now as u64);
            self.exchange();
            for _ in 0..MOST_ROUNDS {
                if self.page.arena.is_none() {
                    break;
                }
                self.page.prepare(64, self.now);
            }
            assert!(self.page.arena.is_none(), "the arena never got ready");
            let input = [0.0; slot::LENGTH];
            let frame = self.page.frame(self.now, &input);
            assert!(frame.is_ok(), "a frame: {:?}", frame.err());
            self.exchange();
        }
    }

    /// Hide the page for `ms`. The browser runs no frames in a hidden tab, but its timers
    /// and socket go on, and so does the server at its own pace (it closes a room whose
    /// clock falls behind).
    fn away(&mut self, ms: f64) {
        self.page.set_hidden(true, self.now);
        self.exchange();
        let back = self.now + ms;
        let mut polled = self.now;
        while self.now < back {
            self.now += FRAME_MS;
            self.host.advance(self.now as u64);
            if self.now - polled >= 250.0 {
                polled = self.now;
                self.page.poll(self.now);
            }
            self.exchange();
        }
        assert!(!self.ended, "the room outlives a hidden page");
        self.page.set_hidden(false, self.now);
    }

    /// Hand over everything the page and the host have for each other.
    fn exchange(&mut self) {
        let now = self.now;
        for _ in 0..MOST_ROUNDS {
            let actions = self.page.take_room_actions();
            let notices = self.page.take_room_notices();
            self.shown += notices
                .iter()
                .filter(|notice| matches!(notice, RoomNotice::BaselineShown))
                .count();
            self.ended |= notices
                .iter()
                .any(|notice| matches!(notice, RoomNotice::Ended(_)));
            let sends = self.host.take_sends();
            if actions.is_empty() && sends.is_empty() {
                return;
            }
            for action in actions {
                match action {
                    ClientAction::OpenSocket { socket, .. } => {
                        self.socket = Some(socket);
                        self.page.socket_opened(socket, now);
                    }
                    ClientAction::Send { socket, text } if self.socket == Some(socket) => {
                        self.host.receive(u64::from(socket), &text, now as u64);
                    }
                    ClientAction::CloseSocket { socket } if self.socket == Some(socket) => {
                        self.drop_socket();
                    }
                    _ => {}
                }
            }
            for event in sends {
                if let HostEvent::Send {
                    connection,
                    message,
                } = event
                    && self.socket.map(u64::from) == Some(connection)
                {
                    let socket = connection as u32;
                    match message {
                        Message::Text(text) => self.page.socket_message(socket, &text, now),
                        Message::Binary(bytes) => self.page.socket_binary(socket, &bytes, now),
                    }
                }
            }
        }
        panic!("the page and the host never stop talking");
    }

    fn drop_socket(&mut self) {
        if let Some(socket) = self.socket.take() {
            self.host.disconnect(u64::from(socket), self.now as u64);
            self.page.socket_closed(socket, 1006, self.now);
        }
    }

    /// The covers' renderer instances by cover: a full state that builds the round again
    /// replaces them all, one that keeps its views only those of covers that changed.
    fn covers(&self) -> Vec<(u32, InstanceId)> {
        let inspection = self.page.view.inspect();
        let covers = inspection.covers.iter();
        covers.map(|cover| (cover.id, cover.instance)).collect()
    }

    /// Run until another full state is drawn; whether the views were kept through it.
    fn next_full_state(&mut self, after: &str) -> bool {
        let (before, shown) = (self.covers(), self.shown);
        // Reconnecting waits a few seconds between tries.
        for _ in 0..(10_000.0 / FRAME_MS) as usize {
            self.run(FRAME_MS);
            assert!(!self.ended, "{after}: the room ended");
            if self.shown > shown {
                let now = self.covers();
                let same = now.iter().filter(|cover| before.contains(cover)).count();
                assert!(same == 0 || same * 2 > now.len(), "{same} of {}", now.len());
                return same > 0;
            }
        }
        panic!("{after}: no full state in 10 s");
    }
}

#[test]
fn a_return_a_closed_menu_and_a_reconnect_keep_the_rounds_views() {
    on_a_deep_stack(a_return_a_closed_menu_and_a_reconnect_keep_the_rounds_views_here);
}

fn a_return_a_closed_menu_and_a_reconnect_keep_the_rounds_views_here() {
    let mut room = Room::new(MapId::Quarry);
    for away_ms in [1000.0, 25_000.0] {
        room.away(away_ms);
        let after = format!("back after {away_ms} ms");
        assert!(room.next_full_state(&after), "{after}");
        assert!(room.page.active_input(), "{after}: driving again");
    }
    assert!(room.page.pause(room.now), "the menu opens");
    room.run(500.0);
    room.page.resume(room.now);
    assert!(room.next_full_state("menu closed"), "the menu closed");
    room.drop_socket();
    assert!(room.next_full_state("socket dropped"), "reconnected");
}

#[test]
fn nothing_missed_is_heard_on_a_return() {
    on_a_deep_stack(nothing_missed_is_heard_on_a_return_here);
}

fn nothing_missed_is_heard_on_a_return_here() {
    let mut room = Room::new(MapId::Village);
    room.run(3000.0);
    room.page.take_events();
    room.away(25_000.0);
    room.next_full_state("back after 25 s");
    let heard = room.page.take_events().events.len();
    // Bots fight on: a frame or two of their battle, not 25 seconds of it.
    assert!(heard < 12, "{heard} events at once");
}

#[test]
fn a_new_round_and_a_restarted_server_build_their_views() {
    on_a_deep_stack(a_new_round_and_a_restarted_server_build_their_views_here);
}

fn a_new_round_and_a_restarted_server_build_their_views_here() {
    let mut room = Room::new(MapId::Quarry);
    let round = room.page.shown_round.clone();
    assert!(round.is_some());
    // The host ends the battle and starts the next, on the same map.
    assert!(room.page.pause(room.now));
    room.run(200.0);
    room.page.end(room.now);
    room.run(500.0);
    room.page.start(room.now);
    assert!(!room.next_full_state("next battle"), "a new round");
    let next = room.page.shown_round.clone();
    assert_ne!(next, round);

    // Another match of the same round number is another round.
    room.page.shown_round = next.map(|(round, _)| (round, "epoch-0".into()));
    room.away(1000.0);
    assert!(!room.next_full_state("another epoch"), "another epoch");

    // The server restarts, and the room's next match has nothing to do with the last.
    room.host = host("epoch-2");
    room.drop_socket();
    for _ in 0..(10_000.0 / FRAME_MS) as usize {
        room.run(FRAME_MS);
        if room.page.client.connected {
            break;
        }
    }
    assert!(room.page.client.connected, "joined again");
    room.page.start(room.now);
    assert!(!room.next_full_state("server restarted"), "another match");
    let shown = room.page.shown_round.as_ref();
    assert_eq!(shown.map(|(_, epoch)| epoch.as_str()), Some("epoch-2"));
}

/// The views on screen are of another arena than the state's (never expected of a room):
/// it is built rather than patched together.
#[test]
fn a_state_of_another_arena_is_built_even_in_the_same_round() {
    on_a_deep_stack(a_state_of_another_arena_is_built_even_in_the_same_round_here);
}

fn a_state_of_another_arena_is_built_even_in_the_same_round_here() {
    let mut room = Room::new(MapId::Quarry);
    let mut other = Room::new(MapId::Village);
    std::mem::swap(&mut room.page.view, &mut other.page.view);
    room.page.pause(room.now);
    room.run(200.0);
    room.page.resume(room.now);
    assert!(!room.next_full_state("menu closed"));
    let theme = room.page.view.inspect().theme;
    assert_eq!(theme, Some("quarry"));
}
