//! HTTP routes, the `/room/CODE` WebSocket upgrade, connection limits and shutdown.

use std::collections::HashMap;
use std::convert::Infallible;
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use bytes::Bytes;
use http_body_util::combinators::BoxBody;
use http_body_util::{BodyExt, Empty, Full};
use hyper::body::Incoming as RequestBody;
use hyper::header::{self, HeaderMap, HeaderValue};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::{TokioIo, TokioTimer};
use serde::Serialize;
use sloppy_core::net::player_names::NameRule;
use sloppy_core::net::room_list::RoomListing;
use tokio::net::{TcpListener, ToSocketAddrs};
use tokio::sync::{Notify, mpsc, oneshot, watch};
use tokio::task::JoinHandle;
use tokio::time::Instant;

use crate::config::BuildInfo;
use crate::dashboard::{self, Dashboard, PAGE_HEADERS};
use crate::directory::{self, DirectoryOptions};
use crate::host::HostFactory;
use crate::monitor::{
    BusyProbe, LAG_PROBE_INTERVAL_MS, LagRecorder, LiveReading, MonitorInput, READING_INTERVAL_MS,
    ServerMonitor, ServerStats, WallClock, iso_time,
};
use crate::process_stats;
use crate::protocol::{CONTENT_VERSION, PROTOCOL_VERSION, SERVER_BUILD, is_room_code};
use crate::rate_limit::RateLimit;
use crate::room_catalog::RoomCatalog;
use crate::room_task::{
    Admission, Registry, RoomCommand, RoomHandle, ServerRoomEvents, spawn_room,
};
use crate::session::{Clock, MAX_PENDING_CONNECTIONS, RoomSample, RoomSocket};
use crate::shared_frames::Sharing;
use crate::socket::{self, Ending, RoomLink, SocketHandle};
use crate::websocket::{self, Codec, Role, extension};
use crate::wire::{ConnectionBytes, CountingIo, WireTotals};

/// Live rooms per process. A busy room measured about 3–4 ms of each 50 ms on the one-vCPU
/// VPS when it sent 20 batches a second (sending every tick costs more), so ten busy rooms
/// used roughly two thirds of it, leaving headroom for bursts. Raise it with `MAX_ROOMS` on
/// a larger host. Joining an existing room is never refused by this cap.
pub const DEFAULT_MAX_ROOMS: usize = 10;
/// Concurrent sockets from one IP; covers a 32-bot traffic swarm sharing an egress address.
pub const DEFAULT_MAX_SOCKETS_PER_IP: usize = 32;
/// Headroom over `MAX_CLIENT_MESSAGE_BYTES`; the session enforces the exact protocol limit.
pub const MAX_FRAME_BYTES: usize = 8192;
/// Time given to clients to finish closing handshakes when the server stops.
const SHUTDOWN_GRACE: Duration = Duration::from_secs(1);
/// Slow request headers are cut off, like Node's `headersTimeout`.
const HEADER_READ_TIMEOUT: Duration = Duration::from_secs(30);
/// A room that does not answer a monitor sample by then is left out of the reading.
const SAMPLE_TIMEOUT: Duration = Duration::from_millis(500);
const LOCAL_ADDRESSES: [&str; 3] = ["127.0.0.1", "::1", "::ffff:127.0.0.1"];

pub type Log = Arc<dyn Fn(&str) + Send + Sync>;
type Body = BoxBody<Bytes, Infallible>;

pub struct ServerOptions {
    /// Take the client IP from the last `X-Forwarded-For` hop (the local reverse proxy).
    pub trust_proxy: bool,
    pub max_rooms: usize,
    pub max_sockets_per_ip: usize,
    /// Room lifecycle and summary lines; the binary prints them (the systemd journal).
    pub log: Log,
    /// The commit and build time `/health` reports beside the build stamps.
    pub build: BuildInfo,
    /// The server directory to announce this server and its rooms to (`DIRECTORY_URL`).
    pub directory: Option<DirectoryOptions>,
    /// The environment this server serves (`SERVER_ENVIRONMENT`), which titles the dashboard.
    pub environment: Option<String>,
    /// The names its rooms seat players under.
    pub names: NameRule,
}

impl ServerOptions {
    pub fn new(trust_proxy: bool) -> Self {
        Self {
            trust_proxy,
            max_rooms: DEFAULT_MAX_ROOMS,
            max_sockets_per_ip: DEFAULT_MAX_SOCKETS_PER_IP,
            log: Arc::new(|line| println!("{line}")),
            build: BuildInfo::default(),
            directory: None,
            environment: None,
            names: NameRule::Typed,
        }
    }
}

struct Limits {
    connection: RateLimit,
    entry: RateLimit,
    directory: RateLimit,
    dashboard: RateLimit,
}

type SpawnRoom = Box<dyn Fn(&str, u64) -> RoomHandle + Send + Sync>;

struct Shared {
    options: ServerOptions,
    clock: Clock,
    registry: Arc<Registry>,
    /// Wakes the lag probe, which rests while no room is open.
    room_opened: Notify,
    next_instance: AtomicU64,
    spawn_room: SpawnRoom,
    catalog: Arc<Mutex<RoomCatalog>>,
    limits: Mutex<Limits>,
    sockets_by_ip: Mutex<HashMap<String, usize>>,
    open_sockets: AtomicUsize,
    wire: Arc<WireTotals>,
    monitor: Arc<Mutex<ServerMonitor>>,
    dashboard: Mutex<Dashboard>,
    /// The dashboard page, titled with the environment once at startup.
    dashboard_page: Bytes,
    stopping: AtomicBool,
    terminate: watch::Sender<bool>,
    /// The last reading of proxied connections failed; logged once until one succeeds.
    proxied_unreadable: AtomicBool,
}

/// The multiplayer host: `/health` (and `/health/`), `/rooms`, `/servers`, the `/room/CODE`
/// WebSocket, the public `/dashboard` and `/stats`, and announcements to the server directory.
pub struct MultiplayerServer {
    shared: Arc<Shared>,
    address: SocketAddr,
    tasks: Vec<JoinHandle<()>>,
}

fn unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

fn busy_probe() -> BusyProbe {
    let metrics = tokio::runtime::Handle::current().metrics();
    Box::new(move || {
        let workers = metrics.num_workers();
        let busy = (0..workers)
            .map(|worker| metrics.worker_total_busy_duration(worker))
            .sum();
        (busy, workers)
    })
}

impl MultiplayerServer {
    /// Binds the listener and starts serving, the monitor and the lag probe.
    pub async fn listen<F: HostFactory>(
        options: ServerOptions,
        factory: F,
        address: impl ToSocketAddrs,
    ) -> std::io::Result<Self> {
        let listener = TcpListener::bind(address).await?;
        let address = listener.local_addr()?;
        let epoch = Instant::now();
        let clock: Clock = Arc::new(move || epoch.elapsed().as_millis() as u64);
        let wall: WallClock = Arc::new(unix_ms);
        let lag = Arc::new(LagRecorder::default());
        let log = options.log.clone();
        let mut monitor = ServerMonitor::new(wall, Box::new(move |line| log(line)))
            .with_runtime(lag.clone(), busy_probe());
        monitor.start();
        let monitor = Arc::new(Mutex::new(monitor));
        let catalog = Arc::new(Mutex::new(RoomCatalog::default()));
        let registry: Arc<Registry> = Arc::default();
        let rooms_changed = Arc::new(Notify::new());
        let factory = Arc::new(factory);
        let names = options.names;
        let spawn_room: SpawnRoom = {
            let (clock, catalog, monitor, registry, rooms_changed) = (
                clock.clone(),
                catalog.clone(),
                monitor.clone(),
                registry.clone(),
                rooms_changed.clone(),
            );
            Box::new(move |code, instance| {
                let events = ServerRoomEvents {
                    room: code.to_string(),
                    catalog: catalog.clone(),
                    monitor: monitor.clone(),
                    clock: clock.clone(),
                    rooms_changed: rooms_changed.clone(),
                };
                spawn_room(
                    code.to_string(),
                    instance,
                    factory.clone(),
                    names,
                    clock.clone(),
                    epoch,
                    events,
                    registry.clone(),
                )
            })
        };
        let (terminate, _) = watch::channel(false);
        let max_rooms = options.max_rooms;
        let build = options.build.clone();
        let dashboard_page = Bytes::from(dashboard::page(options.environment.as_deref()));
        let shared = Arc::new(Shared {
            options,
            clock,
            registry,
            room_opened: Notify::new(),
            next_instance: AtomicU64::new(1),
            spawn_room,
            catalog,
            limits: Mutex::new(Limits {
                connection: RateLimit::per_minute(60),
                entry: RateLimit::per_minute(120),
                directory: RateLimit::per_minute(120),
                dashboard: RateLimit::per_minute(30),
            }),
            sockets_by_ip: Mutex::default(),
            open_sockets: AtomicUsize::new(0),
            wire: Arc::default(),
            monitor,
            dashboard: Mutex::new(Dashboard::new(max_rooms, build)),
            dashboard_page,
            stopping: AtomicBool::new(false),
            terminate,
            proxied_unreadable: AtomicBool::new(false),
        });
        let mut tasks = vec![
            tokio::spawn(accept_loop(shared.clone(), listener)),
            tokio::spawn(monitor_loop(shared.clone())),
            tokio::spawn(lag_probe(shared.clone(), lag)),
        ];
        if let Some(options) = shared.options.directory.clone() {
            let listed = shared.clone();
            let announcement = move || {
                let listing = listing(&listed);
                directory::Announcement {
                    body: serde_json::to_string(&listing).expect("listing serializes"),
                    rooms: listing.rooms,
                }
            };
            let log = shared.options.log.clone();
            tasks.push(tokio::spawn(directory::announce(
                options,
                announcement,
                rooms_changed,
                log,
            )));
        }
        Ok(Self {
            shared,
            address,
            tasks,
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.address
    }

    /// Live room codes, oldest room first.
    pub fn room_codes(&self) -> Vec<String> {
        let rooms = self.shared.registry.lock().expect("room registry");
        let mut codes: Vec<(u64, String)> = rooms
            .iter()
            .map(|(code, room)| (room.instance, code.clone()))
            .collect();
        codes.sort();
        codes.into_iter().map(|(_, code)| code).collect()
    }

    /// Takes a reading now (and shows it on the dashboard), as the one-second timer does.
    pub async fn read_now(&self) -> LiveReading {
        publish(&self.shared, |monitor, input| (monitor.read(input), ()))
            .await
            .0
    }

    /// Takes a `/stats` sample now, as every tenth timer reading does.
    pub async fn sample_now(&self) -> ServerStats {
        publish(&self.shared, ServerMonitor::sample).await.1
    }

    /// Resets every room (`room-reset`, close code 1012), gives clients a second to finish
    /// closing, then cuts every remaining connection.
    pub async fn close(self) {
        let shared = &self.shared;
        shared.stopping.store(true, Ordering::Relaxed);
        shared.dashboard.lock().expect("dashboard").close();
        // Stop accepting, sampling and probing first.
        for task in &self.tasks {
            task.abort();
        }
        let rooms: Vec<RoomHandle> = shared
            .registry
            .lock()
            .expect("room registry")
            .values()
            .cloned()
            .collect();
        let mut pending = Vec::new();
        for room in rooms {
            let (done, finished) = oneshot::channel();
            let reset = RoomCommand::Reset {
                reason: "server-restart".into(),
                done,
            };
            if room.sender.send(reset).await.is_ok() {
                pending.push(finished);
            }
        }
        for finished in pending {
            let _ = finished.await;
        }
        let deadline = Instant::now() + SHUTDOWN_GRACE;
        while shared.open_sockets.load(Ordering::Relaxed) > 0 && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        shared.terminate.send_replace(true);
    }
}

async fn accept_loop(shared: Arc<Shared>, listener: TcpListener) {
    loop {
        let (stream, peer) = match listener.accept().await {
            Ok(accepted) => accepted,
            Err(error) => {
                // Out of file descriptors and similar: back off instead of spinning.
                eprintln!("accept failed: {error}");
                tokio::time::sleep(Duration::from_millis(100)).await;
                continue;
            }
        };
        let _ = stream.set_nodelay(true);
        tokio::spawn(serve_connection(shared.clone(), stream, peer));
    }
}

async fn serve_connection(shared: Arc<Shared>, stream: tokio::net::TcpStream, peer: SocketAddr) {
    let bytes = ConnectionBytes::new(shared.wire.clone());
    let io = TokioIo::new(CountingIo::new(stream, bytes.clone()));
    let service = {
        let shared = shared.clone();
        service_fn(move |request| {
            let (shared, bytes) = (shared.clone(), bytes.clone());
            async move { Ok::<_, Infallible>(route(&shared, request, peer, bytes).await) }
        })
    };
    let connection = http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(HEADER_READ_TIMEOUT)
        .serve_connection(io, service)
        .with_upgrades();
    let mut terminate = shared.terminate.subscribe();
    tokio::select! {
        _ = connection => {}
        () = socket::stopped(&mut terminate) => {}
    }
}

fn text_body(text: impl Into<Bytes>) -> Body {
    Full::new(text.into()).boxed()
}

fn empty_body() -> Body {
    Empty::new().boxed()
}

enum Reply {
    None,
    Text(&'static str),
    Json(String),
}

/// A response like the TypeScript `reply`: extra headers, then a content type for a body.
fn reply(status: u16, body: Reply, headers: &[(&str, &str)]) -> Response<Body> {
    let mut response = Response::builder().status(status);
    for (name, value) in headers {
        response = response.header(*name, *value);
    }
    let (content_type, body) = match body {
        Reply::None => (None, empty_body()),
        Reply::Text(text) => (Some("text/plain"), text_body(text)),
        Reply::Json(json) => (Some("application/json"), text_body(json)),
    };
    if let Some(content_type) = content_type {
        response = response.header(header::CONTENT_TYPE, content_type);
    }
    response.body(body).expect("valid response")
}

fn header_text<'a>(headers: &'a HeaderMap, name: &str) -> &'a str {
    headers
        .get(name)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("")
}

/// The last entry of the last `name` line: what the local proxy added.
fn last_hop<'a>(headers: &'a HeaderMap, name: &str) -> Option<&'a str> {
    headers
        .get_all(name)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .next_back()
        .and_then(|value| value.rsplit(',').next())
        .map(str::trim)
        .filter(|hop| !hop.is_empty())
}

fn client_ip(shared: &Shared, headers: &HeaderMap, peer: SocketAddr) -> String {
    if shared.options.trust_proxy
        && let Some(hop) = last_hop(headers, "x-forwarded-for")
    {
        return hop.to_string();
    }
    peer.ip().to_string()
}

/// The address this request reached the server at, for `/servers`: its Host, over `wss://`
/// when a trusted proxy received it over HTTPS (Caddy sets `X-Forwarded-Proto`).
fn public_url(trust_proxy: bool, headers: &HeaderMap) -> String {
    let https = trust_proxy
        && last_hop(headers, "x-forwarded-proto")
            .is_some_and(|proto| proto.eq_ignore_ascii_case("https"));
    let scheme = if https { "wss" } else { "ws" };
    format!("{scheme}://{}", header_text(headers, "host"))
}

/// The player's address (`ip`, from [`client_ip`]) and source port as a proxy on this
/// host forwards them (`X-Forwarded-For`, `X-Client-Port`), when the server trusts its
/// proxy.
fn forwarded_client(shared: &Shared, headers: &HeaderMap, ip: &str) -> Option<SocketAddr> {
    if !shared.options.trust_proxy {
        return None;
    }
    let port = header_text(headers, "x-client-port")
        .rsplit(',')
        .next()?
        .trim()
        .parse()
        .ok()?;
    let ip: IpAddr = ip.parse().ok()?;
    Some(SocketAddr::new(ip.to_canonical(), port))
}

fn is_upgrade(headers: &HeaderMap) -> bool {
    headers.contains_key(header::UPGRADE)
        && headers
            .get_all(header::CONNECTION)
            .iter()
            .filter_map(|value| value.to_str().ok())
            .flat_map(|value| value.split(','))
            .any(|token| token.trim().eq_ignore_ascii_case("upgrade"))
}

/// The valid room code in `/room/CODE`, or `None` for any other path.
fn room_path(path: &str) -> Option<&str> {
    path.strip_prefix("/room/")
        .filter(|code| is_room_code(code))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Health<'a> {
    /// The release version players see, `1.1.0.628`.
    #[serde(skip_serializing_if = "Option::is_none")]
    version: Option<&'a str>,
    /// The protocol number joins must present, which clients and the traffic bots read.
    protocol: u32,
    content_version: &'static str,
    server_build: &'static str,
    // The same fields as the page's `/health`, when the image recorded them.
    #[serde(skip_serializing_if = "Option::is_none")]
    commit: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    dirty: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    built_at: Option<&'a str>,
}

fn health(build: &BuildInfo) -> Health<'_> {
    Health {
        version: build.release.as_deref(),
        protocol: PROTOCOL_VERSION,
        content_version: CONTENT_VERSION,
        server_build: SERVER_BUILD,
        commit: build.commit.as_deref(),
        dirty: build.commit.as_ref().map(|_| build.dirty),
        built_at: build.built_at.as_deref(),
    }
}

/// What the server directory lists for this server: `/health`'s fields, when the process
/// started, its load and every room, extra levels included.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Listing<'a> {
    #[serde(flatten)]
    health: Health<'a>,
    /// ISO 8601, UTC.
    started_at: String,
    /// Players seated since the process started (`/stats` `totals.joins`): every join
    /// counts, a reconnect included.
    joins: u64,
    /// From the latest `/stats` sample; none in the first ten seconds.
    #[serde(flatten)]
    load: Option<Load>,
    rooms: Vec<RoomListing>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Load {
    /// The process's CPU time over the sample window, in percent of one core.
    cpu_percent: f64,
    cpus: usize,
    #[serde(rename = "rssMB")]
    rss_mb: f64,
    #[serde(rename = "hostMemoryMB")]
    host_memory_mb: f64,
}

fn listing(shared: &Shared) -> Listing<'_> {
    let now = (shared.clock)();
    let (started_ms, joins, load) = {
        let monitor = shared.monitor.lock().expect("monitor");
        let load = monitor.latest.as_ref().map(|stats| Load {
            cpu_percent: stats.cpu_percent,
            cpus: process_stats::cpu_count(),
            rss_mb: stats.rss_mb,
            host_memory_mb: (process_stats::host_memory().0 as f64 / (1024.0 * 1024.0)).round(),
        });
        (monitor.started_ms(), monitor.joins(), load)
    };
    Listing {
        health: health(&shared.options.build),
        started_at: iso_time(started_ms),
        joins,
        load,
        rooms: shared.catalog.lock().expect("catalog").list(now, true),
    }
}

/// `/servers`: this server as the directory lists it, so a lone server is its own directory.
#[derive(Serialize)]
struct Servers<'a> {
    servers: [ListedServer<'a>; 1],
}

#[derive(Serialize)]
struct ListedServer<'a> {
    url: String,
    #[serde(flatten)]
    listing: Listing<'a>,
}

async fn route(
    shared: &Arc<Shared>,
    mut request: Request<RequestBody>,
    peer: SocketAddr,
    bytes: Arc<ConnectionBytes>,
) -> Response<Body> {
    if is_upgrade(request.headers()) {
        return upgrade(shared, &mut request, peer, bytes);
    }
    let path = request.uri().path();
    let headers = request.headers();
    match path {
        // `/health/` too, matching the static page's `/health/` that GitHub Pages redirects to.
        "/health" | "/health/" => {
            // Pretty-printed because operators read it in a browser; /rooms stays compact.
            let health = health(&shared.options.build);
            let body = serde_json::to_string_pretty(&health).expect("health serializes") + "\n";
            reply(200, Reply::Json(body), &[])
        }
        "/stats" => {
            // Public, like the dashboard: its full room codes add only rooms whose players
            // are all reconnecting to what `/rooms` lists. Before the first sample only a
            // direct local request (the update timer's) samples on demand, since every
            // sample takes the rooms' counters and ends the monitor's window early.
            // Proxied requests carry X-Forwarded-For.
            let latest = shared.monitor.lock().expect("monitor").latest.clone();
            let stats = match latest {
                Some(stats) => stats,
                None if LOCAL_ADDRESSES.contains(&peer.ip().to_string().as_str())
                    && !headers.contains_key("x-forwarded-for") =>
                {
                    publish(shared, ServerMonitor::sample).await.1
                }
                None => {
                    return reply(
                        503,
                        Reply::Text("No reading yet; try again shortly"),
                        &[("Retry-After", "10")],
                    );
                }
            };
            let json = serde_json::to_string(&stats).expect("stats serialize");
            reply(200, Reply::Json(json), &[("Cache-Control", "no-store")])
        }
        // The bare address shows the dashboard: people open it in a browser, and scripts
        // read /health.
        "/" | "/dashboard" | "/dashboard/" => {
            let mut response = Response::builder().status(200);
            for (name, value) in PAGE_HEADERS {
                response = response.header(name, value);
            }
            response
                .body(text_body(shared.dashboard_page.clone()))
                .expect("valid response")
        }
        "/dashboard/stream" => {
            let ip = client_ip(shared, headers, peer);
            let now = (shared.clock)();
            if !shared
                .limits
                .lock()
                .expect("limits")
                .dashboard
                .allow(&ip, now)
            {
                return reply(
                    429,
                    Reply::Text("Too many dashboard connections; try again shortly"),
                    &[],
                );
            }
            let stream = {
                let monitor = shared.monitor.lock().expect("monitor");
                shared.dashboard.lock().expect("dashboard").stream(&monitor)
            };
            match stream {
                None => reply(503, Reply::Text("Too many dashboard viewers"), &[]),
                Some(stream) => Response::builder()
                    .status(200)
                    .header(header::CONTENT_TYPE, "text/event-stream")
                    .header(header::CACHE_CONTROL, "no-store")
                    .body(stream.boxed())
                    .expect("valid response"),
            }
        }
        "/rooms" | "/servers" => {
            let origin = header_text(headers, "origin");
            let cors = [
                ("Access-Control-Allow-Origin", origin),
                ("Cache-Control", "no-store"),
                ("Vary", "Origin"),
            ];
            if request.method() != Method::GET {
                return reply(405, Reply::None, &cors);
            }
            let ip = client_ip(shared, headers, peer);
            let now = (shared.clock)();
            if !shared
                .limits
                .lock()
                .expect("limits")
                .directory
                .allow(&ip, now)
            {
                return reply(
                    429,
                    Reply::Text("Too many refreshes; try again shortly"),
                    &cors,
                );
            }
            if path == "/servers" {
                let servers = Servers {
                    servers: [ListedServer {
                        url: public_url(shared.options.trust_proxy, headers),
                        listing: listing(shared),
                    }],
                };
                let json = serde_json::to_string(&servers).expect("servers serialize");
                return reply(200, Reply::Json(json), &cors);
            }
            // Battle Setup asks for every room. Plain requests, such as the traffic bots',
            // see only rooms on standard maps.
            let extra_levels = request
                .uri()
                .query()
                .unwrap_or("")
                .split('&')
                .any(|pair| pair.split('=').next() == Some("debug"));
            let rooms = shared
                .catalog
                .lock()
                .expect("catalog")
                .list(now, extra_levels);
            let json = serde_json::to_string(&serde_json::json!({ "rooms": rooms }))
                .expect("rooms serialize");
            reply(200, Reply::Json(json), &cors)
        }
        _ if room_path(path).is_some() => reply(426, Reply::Text("WebSocket required"), &[]),
        _ => reply(404, Reply::Text("Not found"), &[]),
    }
}

/// A refused upgrade, written like the TypeScript's raw response: the reason phrase is
/// the message and the connection closes.
fn refuse(status: u16, text: &'static str) -> Response<Body> {
    let mut response = reply(status, Reply::Text(text), &[("Connection", "close")]);
    response
        .extensions_mut()
        .insert(hyper::ext::ReasonPhrase::from_static(text.as_bytes()));
    response
}

/// A handshake `ws` itself rejects (after the server's own checks passed).
fn abort_handshake(
    status: StatusCode,
    text: &'static str,
    extra: Option<(&str, &str)>,
) -> Response<Body> {
    let mut response = Response::builder()
        .status(status)
        .header(header::CONNECTION, "close")
        .header(header::CONTENT_TYPE, "text/html");
    if let Some((name, value)) = extra {
        response = response.header(name, value);
    }
    response.body(text_body(text)).expect("valid response")
}

fn upgrade(
    shared: &Arc<Shared>,
    request: &mut Request<RequestBody>,
    peer: SocketAddr,
    bytes: Arc<ConnectionBytes>,
) -> Response<Body> {
    let headers = request.headers();
    let Some(code) = room_path(request.uri().path()).map(str::to_string) else {
        return refuse(404, "Not Found");
    };
    let now = (shared.clock)();
    let ip = client_ip(shared, headers, peer);
    {
        let mut limits = shared.limits.lock().expect("limits");
        if !limits.connection.allow(&ip, now) || !limits.entry.allow("rooms", now) {
            return refuse(429, "Too many room connections; try again shortly");
        }
    }
    let address = match reserve_address(shared, &ip) {
        Ok(address) => address,
        Err(refusal) => return refusal.response(),
    };
    if let Err(refusal) = room_capacity(
        shared,
        &shared.registry.lock().expect("room registry"),
        &code,
    ) {
        return refusal.response();
    }
    // The checks `ws`'s handleUpgrade makes, with its status codes and messages.
    if request.method() != Method::GET {
        return abort_handshake(StatusCode::METHOD_NOT_ALLOWED, "Invalid HTTP method", None);
    }
    if !header_text(headers, "upgrade").eq_ignore_ascii_case("websocket") {
        return abort_handshake(StatusCode::BAD_REQUEST, "Invalid Upgrade header", None);
    }
    let key = header_text(headers, "sec-websocket-key");
    if !websocket::is_valid_key(key) {
        return abort_handshake(
            StatusCode::BAD_REQUEST,
            "Missing or invalid Sec-WebSocket-Key header",
            None,
        );
    }
    if !matches!(header_text(headers, "sec-websocket-version"), "13" | "8") {
        return abort_handshake(
            StatusCode::BAD_REQUEST,
            "Missing or invalid Sec-WebSocket-Version header",
            Some(("Sec-WebSocket-Version", "13, 8")),
        );
    }
    let protocols = header_text(headers, "sec-websocket-protocol");
    let mut offered: Vec<&str> = Vec::new();
    if !protocols.is_empty() {
        for protocol in protocols.split(',').map(str::trim) {
            if !extension::is_token(protocol) || offered.contains(&protocol) {
                return abort_handshake(
                    StatusCode::BAD_REQUEST,
                    "Invalid Sec-WebSocket-Protocol header",
                    None,
                );
            }
            offered.push(protocol);
        }
    }
    let extensions = headers
        .get_all(header::SEC_WEBSOCKET_EXTENSIONS)
        .iter()
        .filter_map(|value| value.to_str().ok());
    let Ok(deflate) = extension::negotiate(extensions) else {
        return abort_handshake(
            StatusCode::BAD_REQUEST,
            "Invalid or unacceptable Sec-WebSocket-Extensions header",
            None,
        );
    };
    let mut response = Response::builder()
        .status(StatusCode::SWITCHING_PROTOCOLS)
        .header(header::UPGRADE, "websocket")
        .header(header::CONNECTION, "Upgrade")
        .header(header::SEC_WEBSOCKET_ACCEPT, websocket::accept_key(key));
    // Without a protocol handler, ws picks the first one offered.
    if let Some(protocol) = offered.first() {
        response = response.header(header::SEC_WEBSOCKET_PROTOCOL, *protocol);
    }
    if let Some(params) = &deflate {
        response = response.header(
            header::SEC_WEBSOCKET_EXTENSIONS,
            HeaderValue::from_str(&params.response_header()).expect("ASCII header"),
        );
    }
    // Node admitted the socket in the same turn as the handshake, so the next request
    // already saw the new room and the address's socket. Reserve both before answering.
    let (handle, output) = socket::socket_pair();
    let handle = handle
        .measured_by(bytes.clone())
        .sharing(Sharing::negotiated(deflate.as_ref()));
    if let Some(client) = forwarded_client(shared, headers, &ip) {
        bytes.forwarded_from(client);
    }
    let reservation = match reserve(shared, &code, &handle) {
        Ok(reservation) => reservation,
        Err(refusal) => return refusal.response(),
    };
    let upgraded = hyper::upgrade::on(request);
    let shared = shared.clone();
    tokio::spawn(async move {
        // Cancellation and every early return release this address's reserved slot.
        let _address = address;
        match upgraded.await {
            Ok(upgraded) => {
                let codec = Codec::new(Role::Server, deflate.as_ref(), MAX_FRAME_BYTES);
                let socket = PendingSocket {
                    code,
                    handle,
                    output,
                    reservation,
                };
                serve_socket(&shared, TokioIo::new(upgraded), codec, socket, bytes).await;
            }
            Err(_) => {
                // The client left before the upgrade finished: release what was reserved.
                if let Ok(Admission::Accepted(id)) = reservation.admission.await {
                    let _ = reservation
                        .room
                        .send(RoomCommand::Closed { id, code: 1006 })
                        .await;
                }
            }
        }
    });
    response.body(empty_body()).expect("valid response")
}

/// A refused upgrade's status and message.
struct Refusal(u16, &'static str);

impl Refusal {
    fn response(self) -> Response<Body> {
        refuse(self.0, self.1)
    }
}

/// Refuses a socket for a full room, or for a new room beyond `MAX_ROOMS`.
fn room_capacity(
    shared: &Shared,
    rooms: &HashMap<String, RoomHandle>,
    code: &str,
) -> Result<(), Refusal> {
    match rooms.get(code) {
        Some(room) if room.connections.load(Ordering::Relaxed) >= MAX_PENDING_CONNECTIONS => {
            Err(Refusal(429, "Room connection limit"))
        }
        None if rooms.len() >= shared.options.max_rooms
            || shared.stopping.load(Ordering::Relaxed) =>
        {
            Err(Refusal(503, "Server is full; try again later"))
        }
        _ => Ok(()),
    }
}

/// A room's pending answer to a socket's `Open`.
struct Reservation {
    room: mpsc::Sender<RoomCommand>,
    admission: oneshot::Receiver<Admission>,
}

/// Queues the socket's `Open` with its room, creating the room when needed.
fn reserve(shared: &Shared, code: &str, handle: &SocketHandle) -> Result<Reservation, Refusal> {
    let mut rooms = shared.registry.lock().expect("room registry");
    loop {
        room_capacity(shared, &rooms, code)?;
        let room = match rooms.get(code) {
            Some(room) => room.sender.clone(),
            None => {
                let instance = shared.next_instance.fetch_add(1, Ordering::Relaxed);
                let room = (shared.spawn_room)(code, instance);
                let sender = room.sender.clone();
                rooms.insert(code.to_string(), room);
                shared.room_opened.notify_one();
                sender
            }
        };
        let (reply, admission) = oneshot::channel();
        let open = RoomCommand::Open {
            socket: handle.clone(),
            reply,
        };
        match room.try_send(open) {
            Ok(()) => return Ok(Reservation { room, admission }),
            Err(mpsc::error::TrySendError::Full(_)) => {
                return Err(Refusal(429, "Room connection limit"));
            }
            // A room leaves the registry before closing its inbox, so this entry is stale.
            Err(mpsc::error::TrySendError::Closed(_)) => {
                rooms.remove(code);
            }
        }
    }
}

/// A connection slot is reserved in the same critical section that checks its limit.
/// Dropping it also covers refused handshakes and cancelled upgrade tasks.
struct AddressReservation {
    shared: Arc<Shared>,
    ip: String,
}

fn reserve_address(shared: &Arc<Shared>, ip: &str) -> Result<AddressReservation, Refusal> {
    let mut by_ip = shared.sockets_by_ip.lock().expect("sockets by ip");
    let open = by_ip.get(ip).copied().unwrap_or(0);
    if open >= shared.options.max_sockets_per_ip {
        return Err(Refusal(429, "Too many open connections from this address"));
    }
    *by_ip.entry(ip.to_string()).or_default() += 1;
    Ok(AddressReservation {
        shared: shared.clone(),
        ip: ip.to_string(),
    })
}

impl Drop for AddressReservation {
    fn drop(&mut self) {
        let mut by_ip = self.shared.sockets_by_ip.lock().expect("sockets by ip");
        if let Some(open) = by_ip.get_mut(&self.ip) {
            *open -= 1;
            if *open == 0 {
                by_ip.remove(&self.ip);
            }
        }
    }
}

/// An upgraded socket on its way into its room.
struct PendingSocket {
    code: String,
    handle: SocketHandle,
    output: socket::SocketOutput,
    reservation: Reservation,
}

/// Runs one room socket from admission to close.
async fn serve_socket<IO>(
    shared: &Arc<Shared>,
    io: IO,
    codec: Codec,
    socket: PendingSocket,
    bytes: Arc<ConnectionBytes>,
) where
    IO: tokio::io::AsyncRead + tokio::io::AsyncWrite + Send,
{
    let PendingSocket {
        code,
        handle,
        output,
        reservation,
    } = socket;
    // The upgraded connection's counters see compressed frames and the handshake.
    bytes.track();
    shared.open_sockets.fetch_add(1, Ordering::Relaxed);
    let admitted = match reservation.admission.await {
        Ok(Admission::Accepted(id)) => Ok(RoomLink {
            id,
            room: reservation.room,
        }),
        Ok(Admission::Full) => Err("Room connection limit"),
        // The room ended between the handshake and the socket's turn: try the code again.
        Ok(Admission::Ended) | Err(_) => admit(shared, &code, &handle).await,
    };
    let link = admitted
        .inspect_err(|reason| handle.close(1013, reason))
        .ok();
    let ending = socket::run(
        io,
        codec,
        output,
        link.as_ref(),
        shared.terminate.subscribe(),
    )
    .await;
    if let Some(link) = link {
        let command = match ending {
            Ending::Failed => RoomCommand::Failed { id: link.id },
            ref ending => RoomCommand::Closed {
                id: link.id,
                code: ending.code(),
            },
        };
        let _ = link.room.send(command).await;
    }
    shared.open_sockets.fetch_sub(1, Ordering::Relaxed);
}

/// Hands a socket to its room again after the one it reserved ended.
async fn admit(
    shared: &Shared,
    code: &str,
    handle: &SocketHandle,
) -> Result<RoomLink, &'static str> {
    loop {
        let Ok(Reservation { room, admission }) = reserve(shared, code, handle) else {
            return Err("Server is full");
        };
        match admission.await {
            Ok(Admission::Accepted(id)) => return Ok(RoomLink { id, room }),
            Ok(Admission::Full) => return Err("Room connection limit"),
            Ok(Admission::Ended) | Err(_) => continue,
        }
    }
}

/// Samples every room (oldest first) plus the socket and wire counters.
async fn gather(shared: &Shared) -> MonitorInput {
    // Before the rooms sample their sockets, so they see this reading.
    match shared.wire.measure_proxied() {
        Ok(()) => shared.proxied_unreadable.store(false, Ordering::Relaxed),
        Err(error) => {
            if !shared.proxied_unreadable.swap(true, Ordering::Relaxed) {
                (shared.options.log)(&format!(
                    "cannot read proxied players' TCP figures: {error}"
                ));
            }
        }
    }
    let mut rooms: Vec<RoomHandle> = shared
        .registry
        .lock()
        .expect("room registry")
        .values()
        .cloned()
        .collect();
    rooms.sort_by_key(|room| room.instance);
    let mut replies = Vec::with_capacity(rooms.len());
    for room in rooms {
        let (reply, answer) = oneshot::channel();
        if room.sender.try_send(RoomCommand::Sample { reply }).is_ok() {
            replies.push(answer);
        }
    }
    let mut samples: Vec<RoomSample> = Vec::with_capacity(replies.len());
    for answer in replies {
        if let Ok(Ok(Some(sample))) = tokio::time::timeout(SAMPLE_TIMEOUT, answer).await {
            samples.push(sample);
        }
    }
    MonitorInput {
        samples,
        sockets: shared.open_sockets.load(Ordering::Relaxed) as u32,
        wire: shared.wire.total(),
        segments: shared.wire.segments(),
    }
}

/// Gathers the rooms' load, lets `take` read it into the monitor, and shows the reading
/// on the dashboard.
async fn publish<T>(
    shared: &Shared,
    take: impl FnOnce(&mut ServerMonitor, MonitorInput) -> (LiveReading, T),
) -> (LiveReading, T) {
    let input = gather(shared).await;
    let mut monitor = shared.monitor.lock().expect("monitor");
    let (reading, value) = take(&mut monitor, input);
    shared
        .dashboard
        .lock()
        .expect("dashboard")
        .broadcast(&reading, &monitor);
    (reading, value)
}

async fn monitor_loop(shared: Arc<Shared>) {
    let mut interval = tokio::time::interval(Duration::from_millis(READING_INTERVAL_MS));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    interval.tick().await;
    loop {
        interval.tick().await;
        publish(&shared, |monitor, input| (monitor.tick(input), ())).await;
    }
}

/// Measures how late the runtime runs a 10 ms timer: the interval between wake-ups.
/// Tokio's timer wheel has millisecond resolution, so an idle server reads a fraction of
/// a millisecond of lag. It rests while no room is open: a machine keeps several
/// servers, most of them empty, and a hundred wake-ups a second is most of an empty
/// server's CPU.
async fn lag_probe(shared: Arc<Shared>, recorder: Arc<LagRecorder>) {
    let mut last = Instant::now();
    loop {
        if shared.registry.lock().expect("room registry").is_empty() {
            // A room opened since the check left its permit, so this returns at once.
            shared.room_opened.notified().await;
            last = Instant::now();
        }
        tokio::time::sleep(Duration::from_millis(LAG_PROBE_INTERVAL_MS)).await;
        let now = Instant::now();
        recorder.record((now - last).as_secs_f64() * 1000.0);
        last = now;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn servers_url_is_secure_only_behind_a_trusted_proxy_that_received_https() {
        let headers = |pairs: &[(&'static str, &'static str)]| {
            let mut map = HeaderMap::new();
            for (name, value) in pairs {
                map.append(*name, HeaderValue::from_static(value));
            }
            map
        };
        let local = headers(&[("host", "127.0.0.1:8787")]);
        assert_eq!(public_url(true, &local), "ws://127.0.0.1:8787");
        let proxied = headers(&[
            ("host", "45-63-56-58.nip.io"),
            ("x-forwarded-proto", "https"),
        ]);
        assert_eq!(public_url(true, &proxied), "wss://45-63-56-58.nip.io");
        assert_eq!(
            public_url(false, &proxied),
            "ws://45-63-56-58.nip.io",
            "a public listener cannot trust the header"
        );
        let plain = headers(&[("host", "example.test"), ("x-forwarded-proto", "http")]);
        assert_eq!(public_url(true, &plain), "ws://example.test");
        // The proxy's own hop is the last one; an earlier https from the client is ignored.
        let spoofed = headers(&[
            ("host", "example.test"),
            ("x-forwarded-proto", "https, http"),
        ]);
        assert_eq!(public_url(true, &spoofed), "ws://example.test");
    }
}
