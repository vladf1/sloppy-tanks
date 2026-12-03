//! A room's snapshot batches compressed once for every client.
//!
//! Every client of a round gets the same batch bytes each tick (see
//! `sloppy_core::net::replication`), so the room deflates them once with a compressor of
//! its own instead of once per socket. That works only while each client's inflater has
//! taken in exactly what this compressor has written since its last restart: with context
//! takeover, a compressed message may refer back to any byte the previous ones produced.
//! A connection falls out of step when it misses a batch (it was hidden) or when its own
//! codec sends it any other compressed message (a baseline, a long text); the next batch
//! it gets then restarts the compressor for every client, which costs that one batch the
//! back-references to earlier ones. Joins, resumes and resyncs do this, a few times a
//! minute at most.
//!
//! A connection that limited the server's window or asked for no context takeover cannot
//! inflate the shared stream, and one without permessage-deflate needs none: those get
//! the batches through their own codec, as before.

use std::sync::Arc;

use sloppy_core::net::match_host::ConnectionId;

use crate::websocket::deflate::{BINARY_COMPRESSION_THRESHOLD, Deflate};
use crate::websocket::{DeflateParams, Role};

/// How a connection takes the room's batches.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sharing {
    /// It inflates the room's shared stream: permessage-deflate with the full window and
    /// context takeover, as browsers offer it.
    Shared,
    /// Its own codec compresses or sends each batch, like any other message.
    Own,
}

impl Sharing {
    /// What a connection that negotiated `deflate` can take.
    pub fn negotiated(deflate: Option<&DeflateParams>) -> Self {
        match deflate {
            Some(params)
                if !params.server_no_context_takeover
                    && params.server_max_window_bits.is_none_or(|bits| bits == 15) =>
            {
                Sharing::Shared
            }
            _ => Sharing::Own,
        }
    }
}

/// One batch as every sharing connection gets it.
#[derive(Debug, PartialEq, Eq)]
pub struct SharedFrame {
    /// The message's payload: deflated without its sync tail when `compressed`.
    pub payload: Vec<u8>,
    pub compressed: bool,
}

/// The room's compressor and the connections whose inflaters follow it.
pub struct SharedFrames {
    /// Made with the room's first sharing connection.
    deflate: Option<Deflate>,
    /// The connections that took every batch since the compressor's last restart and no
    /// other compressed message.
    in_step: Vec<ConnectionId>,
    /// Restarts so far, for the benchmark.
    pub restarts: u64,
}

impl Default for SharedFrames {
    fn default() -> Self {
        Self::new()
    }
}

impl SharedFrames {
    pub fn new() -> Self {
        Self {
            deflate: None,
            in_step: Vec::new(),
            restarts: 0,
        }
    }

    /// `connection` got a compressed message of its own, or left: its inflater no longer
    /// follows the room's stream.
    pub fn diverged(&mut self, connection: ConnectionId) {
        self.in_step.retain(|id| *id != connection);
    }

    /// The batch `message` for the sharing connections `recipients`, the only ones that
    /// follow the stream afterwards. Short batches go uncompressed, as a codec sends them,
    /// and leave every inflater as it was.
    pub fn frame(&mut self, recipients: &[ConnectionId], message: &[u8]) -> Arc<SharedFrame> {
        if message.len() < BINARY_COMPRESSION_THRESHOLD {
            return Arc::new(SharedFrame {
                payload: message.to_vec(),
                compressed: false,
            });
        }
        let deflate = self
            .deflate
            .get_or_insert_with(|| Deflate::new(&DeflateParams::default(), Role::Server));
        if recipients.iter().any(|id| !self.in_step.contains(id)) {
            deflate.restart();
            self.restarts += 1;
        }
        self.in_step.clear();
        self.in_step.extend_from_slice(recipients);
        Arc::new(SharedFrame {
            payload: deflate.compress(message).to_vec(),
            compressed: true,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::websocket::deflate::Deflate;

    fn batch(index: u8) -> Vec<u8> {
        (0..200u8).map(|byte| byte / 7 + index).collect()
    }

    /// A client's inflater, reading what the room sends it.
    fn client() -> Deflate {
        Deflate::new(&DeflateParams::default(), Role::Client)
    }

    #[test]
    fn clients_that_take_every_batch_inflate_the_shared_bytes() {
        let mut room = SharedFrames::new();
        let (mut a, mut b) = (client(), client());
        for index in 0..4 {
            let frame = room.frame(&[1, 2], &batch(index));
            assert!(frame.compressed);
            for client in [&mut a, &mut b] {
                assert_eq!(
                    client.decompress(&frame.payload, 1 << 20).unwrap(),
                    batch(index)
                );
            }
        }
        assert_eq!(room.restarts, 1, "only the first batch starts the stream");
    }

    #[test]
    fn a_client_out_of_step_restarts_the_stream_for_everyone() {
        let mut room = SharedFrames::new();
        let mut a = client();
        let first = room.frame(&[1], &batch(0));
        a.decompress(&first.payload, 1 << 20).unwrap();
        // A joins its own private compressed message (a baseline) between batches.
        let mut own = Deflate::new(&DeflateParams::default(), Role::Server);
        a.decompress(own.compress(&[9; 500]), 1 << 20).unwrap();
        room.diverged(1);
        // B arrives fresh; neither could follow the old stream.
        let mut b = client();
        let second = room.frame(&[1, 2], &batch(1));
        assert_eq!(room.restarts, 2);
        for client in [&mut a, &mut b] {
            assert_eq!(
                client.decompress(&second.payload, 1 << 20).unwrap(),
                batch(1)
            );
        }
        // A connection that missed a batch is out of step too.
        let third = room.frame(&[2], &batch(2));
        b.decompress(&third.payload, 1 << 20).unwrap();
        room.frame(&[1, 2], &batch(3));
        assert_eq!(room.restarts, 3);
    }

    #[test]
    fn short_batches_go_plain_and_keep_the_stream() {
        let mut room = SharedFrames::new();
        room.frame(&[1], &batch(0));
        let short = room.frame(&[1], &[2, 1, 0]);
        assert!(!short.compressed);
        assert_eq!(short.payload, [2, 1, 0]);
        room.frame(&[1], &batch(1));
        assert_eq!(room.restarts, 1);
    }

    #[test]
    fn only_full_windows_with_context_takeover_share() {
        assert_eq!(Sharing::negotiated(None), Sharing::Own);
        assert_eq!(
            Sharing::negotiated(Some(&DeflateParams::default())),
            Sharing::Shared
        );
        let limited = DeflateParams {
            server_max_window_bits: Some(12),
            ..DeflateParams::default()
        };
        assert_eq!(Sharing::negotiated(Some(&limited)), Sharing::Own);
        let full = DeflateParams {
            server_max_window_bits: Some(15),
            ..DeflateParams::default()
        };
        assert_eq!(Sharing::negotiated(Some(&full)), Sharing::Shared);
        let resetting = DeflateParams {
            server_no_context_takeover: true,
            ..DeflateParams::default()
        };
        assert_eq!(Sharing::negotiated(Some(&resetting)), Sharing::Own);
    }
}
