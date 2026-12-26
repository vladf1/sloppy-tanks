//! Audio and HUD events shared by the single-player and room page boundaries.

use serde::{Serialize, Serializer};
use sloppy_core::sim::{SimEvent, SimEventType, Vec2};

use crate::feedback::EventFeedback;
use crate::sounds::{PlannedSound, SoundPlanner};

/// A simulation cue with the viewer-relative feedback the shells need.
#[derive(Clone, Debug, PartialEq)]
pub struct PendingEvent {
    pub event: SimEvent,
    /// The viewer's shot hurt or destroyed an enemy (the hit tick).
    pub player_hit: bool,
    /// The event happened to the viewer's tank.
    pub own: bool,
    /// The clockwise screen angle (radians) of damage the viewer took.
    pub damage_angle: Option<f64>,
    /// The death report, kill-feed row and toast the event brings, if any.
    pub feedback: EventFeedback,
}

/// An event as the page reads it: its kind, tank and label, whether it is the viewer's,
/// where the viewer was hit from, and its feedback. Sounds come planned in the batch and
/// presentation has shown the rest of the cue already.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PageEvent<'a> {
    #[serde(rename = "type")]
    kind: SimEventType,
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    label: Option<&'a str>,
    own: bool,
    damage_angle: Option<f64>,
    #[serde(flatten)]
    feedback: &'a EventFeedback,
}

impl Serialize for PendingEvent {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        PageEvent {
            kind: self.event.kind,
            id: self.event.id,
            label: self.event.label.as_deref(),
            own: self.own,
            damage_angle: self.damage_angle,
            feedback: &self.feedback,
        }
        .serialize(serializer)
    }
}

/// The events waiting since the last drain and the sounds they play.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct EventBatch {
    pub events: Vec<PendingEvent>,
    /// The sounds the events play from the viewer, in the order to start them.
    pub sounds: Vec<PlannedSound>,
}

/// The waiting events as a batch heard from `listener`, with `listener_right` the world
/// X/Z of screen right, which pans the sounds; the queue starts again empty.
pub fn take_events(
    events: &mut Vec<PendingEvent>,
    listener: (f64, f64),
    listener_right: (f64, f64),
    sounds: &mut SoundPlanner,
) -> EventBatch {
    let mut batch = EventBatch::default();
    take_events_into(events, listener, listener_right, sounds, &mut batch);
    batch
}

/// [`take_events`] into `batch`, a batch the shell keeps between drains: the queue gets
/// the batch's emptied events back, so once both have grown a drain allocates nothing.
pub fn take_events_into(
    events: &mut Vec<PendingEvent>,
    listener: (f64, f64),
    listener_right: (f64, f64),
    sounds: &mut SoundPlanner,
    batch: &mut EventBatch,
) {
    let listener = Vec2::new(listener.0, listener.1);
    let listener_right = Vec2::new(listener_right.0, listener_right.1);
    batch.events.clear();
    std::mem::swap(events, &mut batch.events);
    batch.sounds.clear();
    sounds.plan_into(&batch.events, listener, listener_right, &mut batch.sounds);
}

/// `batch` as the page reads it, written directly to JSON without copying events into
/// intermediate object maps. The `queue` it was taken from gets its allocation back, and
/// the returned text owns everything the page reads.
pub fn batch_json(batch: EventBatch, queue: &mut Vec<PendingEvent>) -> String {
    let text = serde_json::to_string(&batch).expect("page events serialize");
    *queue = batch.events;
    queue.clear();
    text
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    use sloppy_core::sim::SimEventType;

    /// The drained batch as the page parses it, heard by a fresh sound planner.
    fn drain(
        events: &mut Vec<PendingEvent>,
        listener: (f64, f64),
        listener_right: (f64, f64),
    ) -> Value {
        let mut sounds = SoundPlanner::default();
        let batch = take_events(events, listener, listener_right, &mut sounds);
        let text = batch_json(batch, events);
        serde_json::from_str(&text).unwrap()
    }

    #[test]
    fn an_empty_batch_keeps_the_queue_capacity() {
        let mut events = Vec::with_capacity(8);
        let capacity = events.capacity();
        let value = drain(&mut events, (1.25, -2.5), (0.5, -0.75));
        assert_eq!(value, json!({"events": [], "sounds": []}));
        assert_eq!(events.capacity(), capacity);
    }

    /// A shell's kept batch reads what a fresh one would, and hands the queue back the
    /// vector the previous drain emptied.
    #[test]
    fn a_kept_batch_matches_a_fresh_one_and_trades_vectors_with_the_queue() {
        let event = PendingEvent {
            event: serde_json::from_value(json!({"type": "shot", "x": 1.0, "z": 2.0})).unwrap(),
            player_hit: true,
            own: true,
            damage_angle: None,
            feedback: EventFeedback::default(),
        };
        let (mut kept, mut kept_sounds) = (EventBatch::default(), SoundPlanner::default());
        let mut queue = Vec::new();
        for drain in 0..2 {
            queue.push(event.clone());
            let mut fresh_queue = queue.clone();
            let fresh = take_events(
                &mut fresh_queue,
                (0.0, 0.0),
                (1.0, 0.0),
                &mut kept_sounds.clone(),
            );
            let emptied = kept.events.as_ptr();
            take_events_into(
                &mut queue,
                (0.0, 0.0),
                (1.0, 0.0),
                &mut kept_sounds,
                &mut kept,
            );
            assert_eq!(kept, fresh);
            assert!(queue.is_empty());
            if drain > 0 {
                assert_eq!(queue.as_ptr(), emptied);
            }
            kept.events.clear();
        }
    }

    #[test]
    fn the_page_reads_the_kind_tank_label_and_viewer_fields_with_text_escaped() {
        let event = json!({
            "type": "death", "x": 1.25, "z": -2.5,
            "id": 7, "owner": 2, "ownerLife": 3, "weapon": "rocket", "team": 1,
            "size": 1.5, "label": "Quoted \"hit\"\nbackslash\\tab\t火\u{0000}",
            "color": 16711680, "from": {"x": 3.0, "y": 1.0, "z": -4.0},
            "deathStyle": "burnout", "material": "wood", "force": 2.75,
            "damageSource": {"cause": "rocket", "origin": {"x": 5.0, "z": -6.0}},
            "coverKind": "timber", "height": 2.0,
        });
        let expected = json!({
            "type": "death", "id": 7, "label": "Quoted \"hit\"\nbackslash\\tab\t火\u{0000}",
            "own": false, "damageAngle": -0.75,
        });
        let mut events = vec![PendingEvent {
            event: serde_json::from_value(event).unwrap(),
            player_hit: true,
            own: false,
            damage_angle: Some(-0.75),
            feedback: EventFeedback::default(),
        }];
        // A burnout contributes the hit tick alone. The lethal rocket
        // supplies the spatial explosion at its own point of impact.
        events.push(PendingEvent {
            event: SimEvent::at(SimEventType::Explosion, 1.25, -2.5),
            player_hit: false,
            own: false,
            damage_angle: None,
            feedback: EventFeedback::default(),
        });
        let capacity = events.capacity();
        let value = drain(&mut events, (0.0, 0.0), (1.0, 0.0));
        // JSON objects are compared by parsed data; their key order is not a page API.
        assert_eq!(
            value["events"],
            json!([expected, {"type": "explosion", "own": false, "damageAngle": null}])
        );
        // The viewer's centred hit tick, then the blast 2.8 m away, a little to the right.
        let sounds = value["sounds"].as_array().unwrap();
        assert_eq!(sounds.len(), 2);
        assert_eq!(sounds[0], json!({"sound": "hit", "gain": 0.14, "pan": 0.0}));
        assert_eq!(
            (&sounds[1]["sound"], &sounds[1]["pan"]),
            (&json!("explosion"), &json!(0.05))
        );
        assert!(events.is_empty());
        assert_eq!(events.capacity(), capacity);
        let again = drain(&mut events, (0.0, 0.0), (1.0, 0.0));
        assert_eq!(again["events"], json!([]), "a cue is drained exactly once");
        assert_eq!(again["sounds"], json!([]));
    }

    #[test]
    fn all_event_kinds_keep_order_and_omit_an_absent_tank_and_label() {
        let kinds = [
            (SimEventType::DebrisImpact, "debris-impact"),
            (SimEventType::Notice, "notice"),
            (SimEventType::Shot, "shot"),
            (SimEventType::Impact, "impact"),
            (SimEventType::Explosion, "explosion"),
            (SimEventType::Destroy, "destroy"),
            (SimEventType::Death, "death"),
            (SimEventType::Pickup, "pickup"),
            (SimEventType::Respawn, "respawn"),
            (SimEventType::Hurt, "hurt"),
            (SimEventType::Ricochet, "ricochet"),
            (SimEventType::Laser, "laser"),
            (SimEventType::Promotion, "promotion"),
            (SimEventType::Shatter, "shatter"),
            (SimEventType::Rustle, "rustle"),
            (SimEventType::Landing, "landing"),
        ];
        let mut events: Vec<_> = kinds
            .iter()
            .map(|&(kind, _)| PendingEvent {
                event: SimEvent::at(kind, 0.0, -1.0),
                player_hit: false,
                own: true,
                damage_angle: None,
                feedback: EventFeedback::default(),
            })
            .collect();
        let value = drain(&mut events, (0.0, 0.0), (1.0, 0.0));
        let expected: Vec<_> = kinds
            .iter()
            .map(|&(_, kind)| json!({"type": kind, "own": true, "damageAngle": null}))
            .collect();
        assert_eq!(value["events"], json!(expected));
    }
}
