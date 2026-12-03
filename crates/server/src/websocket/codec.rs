//! Frame parsing and message assembly (RFC 6455 section 5), independent of I/O.

use std::borrow::Cow;

use bytes::{Buf, BufMut, BytesMut};

use super::deflate::{BINARY_COMPRESSION_THRESHOLD, COMPRESSION_THRESHOLD, Deflate};
use super::extension::DeflateParams;
use super::is_valid_close_code;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    /// Reads masked frames and writes unmasked ones.
    Server,
    /// Writes masked frames; used by tests and tools that play a browser.
    Client,
}

const OP_CONTINUATION: u8 = 0x0;
const OP_TEXT: u8 = 0x1;
const OP_BINARY: u8 = 0x2;
const OP_CLOSE: u8 = 0x8;
const OP_PING: u8 = 0x9;
const OP_PONG: u8 = 0xa;
const MAX_CONTROL_PAYLOAD: usize = 125;
/// Longest close reason that fits a control frame after the two-byte code.
const MAX_CLOSE_REASON: usize = MAX_CONTROL_PAYLOAD - 2;

/// Something a peer sent.
#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    Text(String),
    Binary(Vec<u8>),
    Ping(Vec<u8>),
    Pong,
    /// The peer's close frame: its code (`None` when it sent none) and reason.
    Close(Option<u16>, String),
}

/// The peer broke the protocol. `code` is the close code the failure maps to (1002
/// protocol error, 1007 invalid UTF-8, 1009 too large); like `ws`, the server then drops
/// the connection without a closing handshake.
#[derive(Debug, PartialEq, Eq)]
pub struct ProtocolError {
    pub code: u16,
    pub message: &'static str,
}

const fn protocol(message: &'static str) -> ProtocolError {
    ProtocolError {
        code: 1002,
        message,
    }
}

pub(super) const TOO_LARGE: ProtocolError = ProtocolError {
    code: 1009,
    message: "Max payload size exceeded",
};
const INVALID_UTF8: ProtocolError = ProtocolError {
    code: 1007,
    message: "Invalid UTF-8 sequence",
};
pub(super) const INVALID_COMPRESSED: ProtocolError = ProtocolError {
    code: 1007,
    message: "Invalid compressed data",
};

struct Partial {
    opcode: u8,
    compressed: bool,
    payload: Vec<u8>,
}

/// One side of a WebSocket connection's framing and compression state.
pub struct Codec {
    role: Role,
    deflate: Option<Deflate>,
    max_message_bytes: usize,
    partial: Option<Partial>,
}

impl Codec {
    /// `max_message_bytes` bounds every data message after reassembly and inflation.
    pub fn new(role: Role, deflate: Option<&DeflateParams>, max_message_bytes: usize) -> Self {
        Self {
            role,
            deflate: deflate.map(|params| Deflate::new(params, role)),
            max_message_bytes,
            partial: None,
        }
    }

    /// Takes the next complete event out of `buffer`; `Ok(None)` when more bytes are needed.
    pub fn decode(&mut self, buffer: &mut BytesMut) -> Result<Option<Event>, ProtocolError> {
        loop {
            let Some((header, length)) = self.next_frame(buffer)? else {
                return Ok(None);
            };
            // The payload is read where it arrived: only a message's own bytes (or a
            // fragment's, kept for the rest) are copied out of the buffer.
            let event = self.frame(header, &buffer[..length]);
            buffer.advance(length);
            if let Some(event) = event? {
                return Ok(Some(event));
            }
        }
    }

    /// Reads the next frame's header out of `buffer` once its whole payload has arrived,
    /// and unmasks the payload in place: `(header byte, payload length)`, the payload
    /// being the buffer's first `length` bytes.
    fn next_frame(&self, buffer: &mut BytesMut) -> Result<Option<(u8, usize)>, ProtocolError> {
        if buffer.len() < 2 {
            return Ok(None);
        }
        let (first, second) = (buffer[0], buffer[1]);
        let masked = second & 0x80 != 0;
        if masked != (self.role == Role::Server) {
            return Err(protocol(if masked {
                "Unexpected mask"
            } else {
                "Mask required"
            }));
        }
        let (length, mut offset) = match second & 0x7f {
            126 if buffer.len() >= 4 => (u64::from(u16::from_be_bytes([buffer[2], buffer[3]])), 4),
            127 if buffer.len() >= 10 => (
                u64::from_be_bytes(buffer[2..10].try_into().expect("eight bytes")),
                10,
            ),
            126 | 127 => return Ok(None),
            length => (u64::from(length), 2),
        };
        // Refuse before buffering: a frame can never be larger than a whole message.
        if length > self.max_message_bytes as u64 {
            return Err(TOO_LARGE);
        }
        let length = length as usize;
        let mask: Option<[u8; 4]> = if masked {
            if buffer.len() < offset + 4 {
                return Ok(None);
            }
            offset += 4;
            Some(buffer[offset - 4..offset].try_into().expect("four bytes"))
        } else {
            None
        };
        if buffer.len() < offset + length {
            buffer.reserve(offset + length - buffer.len());
            return Ok(None);
        }
        buffer.advance(offset);
        if let Some(mask) = mask {
            for (index, byte) in buffer[..length].iter_mut().enumerate() {
                *byte ^= mask[index % 4];
            }
        }
        Ok(Some((first, length)))
    }

    fn frame(&mut self, header: u8, payload: &[u8]) -> Result<Option<Event>, ProtocolError> {
        let fin = header & 0x80 != 0;
        let rsv1 = header & 0x40 != 0;
        let opcode = header & 0x0f;
        if header & 0x30 != 0 {
            return Err(protocol("RSV2 and RSV3 must be clear"));
        }
        if opcode >= OP_CLOSE {
            if !fin || payload.len() > MAX_CONTROL_PAYLOAD || rsv1 {
                return Err(protocol("Invalid control frame"));
            }
            return match opcode {
                OP_CLOSE => close_event(payload).map(Some),
                OP_PING => Ok(Some(Event::Ping(payload.to_vec()))),
                OP_PONG => Ok(Some(Event::Pong)),
                _ => Err(protocol("Invalid opcode")),
            };
        }
        match (opcode, self.partial.take()) {
            (OP_CONTINUATION, Some(mut partial)) if !rsv1 => {
                if partial.payload.len() + payload.len() > self.max_message_bytes {
                    return Err(TOO_LARGE);
                }
                partial.payload.extend_from_slice(payload);
                if !fin {
                    self.partial = Some(partial);
                    return Ok(None);
                }
                self.message(
                    partial.opcode,
                    partial.compressed,
                    Cow::Owned(partial.payload),
                )
                .map(Some)
            }
            (OP_CONTINUATION, _) => Err(protocol("Unexpected continuation frame")),
            (OP_TEXT | OP_BINARY, None) => {
                if rsv1 && self.deflate.is_none() {
                    return Err(protocol("RSV1 must be clear"));
                }
                if payload.len() > self.max_message_bytes {
                    return Err(TOO_LARGE);
                }
                if !fin {
                    self.partial = Some(Partial {
                        opcode,
                        compressed: rsv1,
                        payload: payload.to_vec(),
                    });
                    return Ok(None);
                }
                // An unfragmented message, the usual one, inflates or copies straight
                // from the buffer.
                self.message(opcode, rsv1, Cow::Borrowed(payload)).map(Some)
            }
            (OP_TEXT | OP_BINARY, Some(_)) => Err(protocol("Expected a continuation frame")),
            _ => Err(protocol("Invalid opcode")),
        }
    }

    /// The event of a whole data message's payload.
    fn message(
        &mut self,
        opcode: u8,
        compressed: bool,
        payload: Cow<'_, [u8]>,
    ) -> Result<Event, ProtocolError> {
        let data = if compressed {
            let deflate = self
                .deflate
                .as_mut()
                .expect("compressed frames need the extension");
            deflate.decompress(&payload, self.max_message_bytes)?
        } else {
            payload.into_owned()
        };
        if opcode == OP_BINARY {
            return Ok(Event::Binary(data));
        }
        String::from_utf8(data)
            .map(Event::Text)
            .map_err(|_| INVALID_UTF8)
    }

    /// Appends one text message as a single frame, compressed when negotiated and worth it.
    pub fn encode_text(&mut self, text: &str, output: &mut BytesMut) {
        match self.deflate.as_mut() {
            Some(deflate) if worth_compressing(false, text.len()) => {
                let packed = deflate.compress(text.as_bytes());
                encode_frame(self.role, 0x80 | 0x40 | OP_TEXT, packed, output);
            }
            _ => encode_frame(self.role, 0x80 | OP_TEXT, text.as_bytes(), output),
        }
    }

    /// Appends one binary message (game state) as a single frame, compressed when
    /// negotiated and at least [`BINARY_COMPRESSION_THRESHOLD`] long.
    pub fn encode_binary(&mut self, bytes: &[u8], output: &mut BytesMut) {
        match self.deflate.as_mut() {
            Some(deflate) if worth_compressing(true, bytes.len()) => {
                let packed = deflate.compress(bytes);
                encode_frame(self.role, 0x80 | 0x40 | OP_BINARY, packed, output);
            }
            _ => encode_frame(self.role, 0x80 | OP_BINARY, bytes, output),
        }
    }

    /// Appends one binary message uncompressed, whatever its length: a message that must
    /// leave the peer's inflater as it is.
    pub fn encode_plain_binary(&mut self, bytes: &[u8], output: &mut BytesMut) {
        encode_frame(self.role, 0x80 | OP_BINARY, bytes, output);
    }

    /// Appends one binary message another compressor already encoded for this connection
    /// (`compressed`: deflated without its sync tail). Its own compressor then restarts
    /// before its next message, since the peer's window now ends with the other's output.
    pub fn encode_encoded_binary(
        &mut self,
        payload: &[u8],
        compressed: bool,
        output: &mut BytesMut,
    ) {
        if compressed {
            self.deflate
                .as_mut()
                .expect("compressed messages need the extension")
                .interleaved();
        }
        let rsv1 = if compressed { 0x40 } else { 0 };
        encode_frame(self.role, 0x80 | rsv1 | OP_BINARY, payload, output);
    }

    pub fn encode_close(&mut self, code: Option<u16>, reason: &str, output: &mut BytesMut) {
        let reason = &reason[..reason.floor_char_boundary(MAX_CLOSE_REASON)];
        let mut payload = Vec::with_capacity(2 + reason.len());
        if let Some(code) = code {
            payload.extend_from_slice(&code.to_be_bytes());
            payload.extend_from_slice(reason.as_bytes());
        }
        encode_frame(self.role, 0x80 | OP_CLOSE, &payload, output);
    }

    pub fn encode_pong(&mut self, payload: &[u8], output: &mut BytesMut) {
        encode_frame(
            self.role,
            0x80 | OP_PONG,
            &payload[..payload.len().min(MAX_CONTROL_PAYLOAD)],
            output,
        );
    }
}

/// Whether a codec with permessage-deflate compresses a text or binary message of `len`
/// bytes: text from [`COMPRESSION_THRESHOLD`], binary state from
/// [`BINARY_COMPRESSION_THRESHOLD`].
pub fn worth_compressing(binary: bool, len: usize) -> bool {
    len >= if binary {
        BINARY_COMPRESSION_THRESHOLD
    } else {
        COMPRESSION_THRESHOLD
    }
}

/// Appends one frame; a client masks its payload.
fn encode_frame(role: Role, header: u8, payload: &[u8], output: &mut BytesMut) {
    let mask_bit = if role == Role::Client { 0x80 } else { 0 };
    output.reserve(payload.len() + 14);
    output.put_u8(header);
    match payload.len() {
        length @ 0..=125 => output.put_u8(mask_bit | length as u8),
        length @ 126..=0xffff => {
            output.put_u8(mask_bit | 126);
            output.put_u16(length as u16);
        }
        length => {
            output.put_u8(mask_bit | 127);
            output.put_u64(length as u64);
        }
    }
    if role == Role::Client {
        let mut mask = [0u8; 4];
        getrandom::fill(&mut mask).expect("operating system randomness");
        output.put_slice(&mask);
        output.extend(
            payload
                .iter()
                .enumerate()
                .map(|(index, byte)| byte ^ mask[index % 4]),
        );
    } else {
        output.put_slice(payload);
    }
}

fn close_event(payload: &[u8]) -> Result<Event, ProtocolError> {
    match payload.len() {
        0 => Ok(Event::Close(None, String::new())),
        1 => Err(protocol("Invalid close frame")),
        _ => {
            let code = u16::from_be_bytes([payload[0], payload[1]]);
            if !is_valid_close_code(code) {
                return Err(protocol("Invalid close code"));
            }
            let reason = std::str::from_utf8(&payload[2..]).map_err(|_| INVALID_UTF8)?;
            Ok(Event::Close(Some(code), reason.to_string()))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair(deflate: Option<&DeflateParams>) -> (Codec, Codec) {
        (
            Codec::new(Role::Server, deflate, 8192),
            Codec::new(Role::Client, deflate, 1 << 20),
        )
    }

    fn decode_all(codec: &mut Codec, bytes: &[u8]) -> Result<Vec<Event>, ProtocolError> {
        let mut buffer = BytesMut::from(bytes);
        let mut events = Vec::new();
        while let Some(event) = codec.decode(&mut buffer)? {
            events.push(event);
        }
        Ok(events)
    }

    #[test]
    fn text_round_trips_both_ways_with_and_without_deflate() {
        let params = DeflateParams::default();
        for deflate in [None, Some(&params)] {
            let (mut server, mut client) = pair(deflate);
            for text in ["hi".to_string(), "é".repeat(700), "x".repeat(5000)] {
                let mut wire = BytesMut::new();
                client.encode_text(&text, &mut wire);
                assert_eq!(
                    decode_all(&mut server, &wire).unwrap(),
                    [Event::Text(text.clone())]
                );
                let mut wire = BytesMut::new();
                server.encode_text(&text, &mut wire);
                assert_eq!(
                    decode_all(&mut client, &wire).unwrap(),
                    [Event::Text(text.clone())]
                );
            }
        }
    }

    #[test]
    fn binary_state_is_compressed_far_below_the_text_threshold() {
        let params = DeflateParams::default();
        let (mut server, mut client) = pair(Some(&params));
        let state: Vec<u8> = (0..200u32).map(|i| (i % 7) as u8).collect();
        for _ in 0..2 {
            let mut wire = BytesMut::new();
            server.encode_binary(&state, &mut wire);
            assert_eq!(
                wire[0],
                0x80 | 0x40 | OP_BINARY,
                "final, compressed, binary"
            );
            assert!(wire.len() < state.len() / 2);
            assert_eq!(
                decode_all(&mut client, &wire).unwrap(),
                [Event::Binary(state.clone())]
            );
        }
        let mut wire = BytesMut::new();
        server.encode_binary(&[2, 1, 3], &mut wire);
        assert_eq!(
            &wire[..],
            [0x80 | OP_BINARY, 3, 2, 1, 3],
            "tiny messages stay plain"
        );
        let (mut plain, mut reader) = pair(None);
        let mut wire = BytesMut::new();
        plain.encode_binary(&state, &mut wire);
        assert_eq!(wire[0], 0x80 | OP_BINARY);
        assert_eq!(
            decode_all(&mut reader, &wire).unwrap(),
            [Event::Binary(state)]
        );
    }

    #[test]
    fn small_messages_stay_uncompressed_and_large_ones_set_rsv1() {
        let params = DeflateParams::default();
        let (mut server, _) = pair(Some(&params));
        let mut wire = BytesMut::new();
        server.encode_text(r#"{"type":"pong","t":1,"tick":0}"#, &mut wire);
        assert_eq!(wire[0], 0x81);
        let mut wire = BytesMut::new();
        server.encode_text(&"{\"type\":\"snapshot\"}".repeat(100), &mut wire);
        assert_eq!(wire[0], 0xc1);
        assert!(wire.len() < 200);
    }

    #[test]
    fn decodes_byte_by_byte_and_reassembles_fragments() {
        let (mut server, _) = pair(None);
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, OP_TEXT, b"hel", &mut wire);
        encode_frame(Role::Client, 0x80 | OP_PING, b"p", &mut wire);
        encode_frame(Role::Client, 0x80 | OP_CONTINUATION, b"lo", &mut wire);
        let mut buffer = BytesMut::new();
        let mut events = Vec::new();
        for byte in wire.iter() {
            buffer.put_u8(*byte);
            while let Some(event) = server.decode(&mut buffer).unwrap() {
                events.push(event);
            }
        }
        assert_eq!(
            events,
            [Event::Ping(b"p".to_vec()), Event::Text("hello".into())]
        );
    }

    #[test]
    fn decodes_several_messages_from_one_buffer_with_control_frames_between_fragments() {
        let params = DeflateParams::default();
        let (mut server, mut client) = pair(Some(&params));
        let text = "{\"type\":\"input\"}".repeat(80);
        let compressed = client
            .deflate
            .as_mut()
            .expect("negotiated")
            .compress(text.as_bytes())
            .to_vec();
        let (head, tail) = compressed.split_at(compressed.len() / 2);
        let state: Vec<u8> = (0..300u32).map(|i| (i * 7) as u8).collect();
        let mut wire = BytesMut::new();
        client.encode_binary(&[1, 2, 3], &mut wire);
        // A compressed message in two fragments: RSV1 on the first alone.
        encode_frame(Role::Client, 0x40 | OP_TEXT, head, &mut wire);
        encode_frame(Role::Client, 0x80 | OP_PING, b"a", &mut wire);
        encode_frame(Role::Client, 0x80 | OP_CONTINUATION, tail, &mut wire);
        // A plain binary message in three, with a pong and a close-free gap.
        encode_frame(Role::Client, OP_BINARY, &state[..100], &mut wire);
        encode_frame(Role::Client, OP_CONTINUATION, &state[100..250], &mut wire);
        encode_frame(Role::Client, 0x80 | OP_PONG, b"", &mut wire);
        encode_frame(
            Role::Client,
            0x80 | OP_CONTINUATION,
            &state[250..],
            &mut wire,
        );
        client.encode_text("short", &mut wire);
        client.encode_binary(&state, &mut wire);
        client.encode_close(Some(1000), "bye", &mut wire);
        assert_eq!(
            decode_all(&mut server, &wire).unwrap(),
            [
                Event::Binary(vec![1, 2, 3]),
                Event::Ping(b"a".to_vec()),
                Event::Text(text),
                Event::Pong,
                Event::Binary(state.clone()),
                Event::Text("short".into()),
                Event::Binary(state),
                Event::Close(Some(1000), "bye".into()),
            ]
        );
    }

    #[test]
    fn fragments_obey_the_continuation_rules() {
        let params = DeflateParams::default();
        let code = |frames: &[(u8, &[u8])]| {
            let mut wire = BytesMut::new();
            for &(header, payload) in frames {
                encode_frame(Role::Client, header, payload, &mut wire);
            }
            decode_all(&mut Codec::new(Role::Server, Some(&params), 8192), &wire)
                .unwrap_err()
                .code
        };
        assert_eq!(
            code(&[(OP_TEXT, b"a"), (0x80 | OP_TEXT, b"b")]),
            1002,
            "a new message before the last one finished"
        );
        assert_eq!(
            code(&[(OP_TEXT, b"a"), (0x80 | 0x40 | OP_CONTINUATION, b"b")]),
            1002,
            "RSV1 on a continuation"
        );
        assert_eq!(
            code(&[(OP_TEXT, b"a"), (OP_PING, b"p")]),
            1002,
            "a fragmented control frame"
        );
        assert_eq!(
            code(&[(0x80 | OP_PING, &[b'p'; 126])]),
            1002,
            "a control frame over 125 bytes"
        );
        assert_eq!(
            code(&[
                (OP_BINARY, &[0; 6000]),
                (0x80 | OP_CONTINUATION, &[0; 3000])
            ]),
            1009,
            "fragments past the message limit"
        );
        assert_eq!(
            code(&[(OP_TEXT, &[b'a', 0xc3]), (0x80 | OP_CONTINUATION, &[0xff])]),
            1007,
            "invalid UTF-8 across fragments"
        );
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, 0x80 | 0x40 | OP_BINARY, &[0xff; 8], &mut wire);
        assert_eq!(
            decode_all(&mut Codec::new(Role::Server, Some(&params), 8192), &wire)
                .unwrap_err()
                .code,
            1007,
            "corrupt compressed data"
        );
    }

    #[test]
    fn close_frames_carry_code_and_reason() {
        let (mut server, mut client) = pair(None);
        let mut wire = BytesMut::new();
        server.encode_close(Some(1012), "server-restart", &mut wire);
        assert_eq!(
            decode_all(&mut client, &wire).unwrap(),
            [Event::Close(Some(1012), "server-restart".into())]
        );
        let mut wire = BytesMut::new();
        client.encode_close(None, "", &mut wire);
        assert_eq!(
            decode_all(&mut server, &wire).unwrap(),
            [Event::Close(None, String::new())]
        );
    }

    #[test]
    fn rejects_protocol_violations() {
        let (mut server, _) = pair(None);
        let code = |bytes: &[u8], server: &mut Codec| decode_all(server, bytes).unwrap_err().code;
        // Unmasked client frame.
        assert_eq!(code(&[0x81, 0x01, b'a'], &mut server), 1002);
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, 0x80 | OP_CONTINUATION, b"x", &mut wire);
        assert_eq!(code(&wire, &mut Codec::new(Role::Server, None, 8192)), 1002);
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, 0x80 | 0x40 | OP_TEXT, b"x", &mut wire);
        assert_eq!(
            code(&wire, &mut Codec::new(Role::Server, None, 8192)),
            1002,
            "RSV1 without deflate"
        );
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, 0x80 | OP_TEXT, &[0xff, 0xfe], &mut wire);
        assert_eq!(code(&wire, &mut Codec::new(Role::Server, None, 8192)), 1007);
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, 0x80 | OP_CLOSE, &[0x03, 0xed], &mut wire);
        assert_eq!(
            code(&wire, &mut Codec::new(Role::Server, None, 8192)),
            1002,
            "close code 1005 is reserved"
        );
        // An oversized frame is refused from its header alone.
        assert_eq!(
            code(
                &[0x81, 0xff, 0, 0, 0, 0, 0, 1, 0, 0],
                &mut Codec::new(Role::Server, None, 8192)
            ),
            1009
        );
        let mut wire = BytesMut::new();
        encode_frame(Role::Client, OP_TEXT, &[b'a'; 5000], &mut wire);
        encode_frame(
            Role::Client,
            0x80 | OP_CONTINUATION,
            &[b'a'; 5000],
            &mut wire,
        );
        assert_eq!(
            code(&wire, &mut Codec::new(Role::Server, None, 8192)),
            1009,
            "fragments add up"
        );
    }

    #[test]
    fn compressed_messages_are_bounded_after_inflation() {
        let params = DeflateParams::default();
        let (mut server, _) = pair(Some(&params));
        let mut sender = Codec::new(Role::Client, Some(&params), 1 << 20);
        let mut wire = BytesMut::new();
        sender.encode_text(&"a".repeat(9000), &mut wire);
        assert!(wire.len() < 200);
        assert_eq!(decode_all(&mut server, &wire).unwrap_err().code, 1009);
    }
}
