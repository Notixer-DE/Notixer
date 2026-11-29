use crate::api::{ApiError, authenticate, lock_account};
use axum::{
    Json,
    body::Bytes,
    extract::{
        Path, State, WebSocketUpgrade,
        ws::{Message, WebSocket},
    },
    http::{HeaderMap, HeaderValue, StatusCode, header},
    response::Response,
};
use loco_rs::app::AppContext;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{
    collections::HashMap,
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::{
    sync::{Mutex, Semaphore, broadcast, watch},
    time::{interval, timeout},
};
use utoipa::ToSchema;
use uuid::Uuid;

const OFFLINE_AGE: Duration = Duration::from_secs(120);
const SESSION_AGE: Duration = Duration::from_secs(2 * 60 * 60);
const IO_TIMEOUT: Duration = Duration::from_secs(5);
const MAX_MESSAGE: usize = 2 * 1024 * 1024;
const MAX_SPECTATORS: usize = 12;

#[derive(Clone)]
pub(crate) struct LiveRooms {
    rooms: Arc<Mutex<HashMap<String, Arc<Room>>>>,
    sockets: Arc<Semaphore>,
}

impl Default for LiveRooms {
    fn default() -> Self {
        Self {
            rooms: Default::default(),
            sockets: Arc::new(Semaphore::new(128)),
        }
    }
}

impl LiveRooms {
    async fn end_where(&self, matches: impl Fn(&Room) -> bool) {
        self.rooms.lock().await.retain(|_, room| {
            if matches(room) {
                room.ended.send_replace(true);
                false
            } else {
                true
            }
        });
    }

    pub(crate) async fn end_account(&self, account: &str) {
        self.end_where(|room| room.account == account).await;
    }

    pub(crate) async fn end_device(&self, device: &str) {
        self.end_where(|room| room.owner == device).await;
    }
}

struct Room {
    owner: String,
    account: String,
    expires: Instant,
    publisher: watch::Sender<Option<Uuid>>,
    viewers: watch::Sender<usize>,
    ended: watch::Sender<bool>,
    frames: broadcast::Sender<Bytes>,
}

fn random_id() -> String {
    let mut bytes = [0_u8; 32];
    rand::rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}

fn store(ctx: &AppContext) -> Result<LiveRooms, ApiError> {
    ctx.shared_store
        .get::<LiveRooms>()
        .ok_or(ApiError(StatusCode::SERVICE_UNAVAILABLE))
}

fn active(room: &Room) -> bool {
    room.expires > Instant::now() && !*room.ended.borrow()
}

#[derive(Serialize, ToSchema)]
pub(crate) struct LiveBroadcast {
    id: String,
    account_only: bool,
}

#[derive(Serialize, ToSchema)]
pub(crate) struct LiveSession {
    id: String,
    host_device: String,
}

fn private_headers() -> [(header::HeaderName, HeaderValue); 1] {
    [(header::CACHE_CONTROL, HeaderValue::from_static("no-store"))]
}

#[utoipa::path(
    get, path = "/api/v1/live", tag = "Live Canvas",
    summary = "List active Live Canvas broadcasts for this account",
    security(("device_token" = [])),
    responses((status = 200, body = Vec<LiveSession>), (status = 401, body = crate::openapi::ErrorBody))
)]
pub(crate) async fn list(
    State(ctx): State<AppContext>,
    headers: HeaderMap,
) -> Result<impl axum::response::IntoResponse, ApiError> {
    let who = authenticate(&ctx.db, &headers).await?;
    let store = store(&ctx)?;
    let rooms = store.rooms.lock().await;
    let sessions = rooms
        .iter()
        .filter(|(_, room)| {
            room.account == who.account
                && room.owner != who.device
                && active(room)
                && room.publisher.borrow().is_some()
        })
        .map(|(id, room)| LiveSession {
            id: id.clone(),
            host_device: room.owner.clone(),
        })
        .collect::<Vec<_>>();
    Ok((private_headers(), Json(sessions)))
}

#[utoipa::path(
    post, path = "/api/v1/live", tag = "Live Canvas",
    summary = "Create a Live Canvas session",
    operation_id = "createLiveSession", security(("device_token" = [])),
    responses((status = 200, body = LiveBroadcast), (status = 401, body = crate::openapi::ErrorBody), (status = 429, description = "Session limit reached", body = crate::openapi::ErrorBody))
)]
pub(crate) async fn create(
    State(ctx): State<AppContext>,
    headers: HeaderMap,
) -> Result<impl axum::response::IntoResponse, ApiError> {
    let who = authenticate(&ctx.db, &headers).await?;
    let account_lock = lock_account(&ctx.db, &who).await?;
    let owner = who.device;
    let store = store(&ctx)?;
    let mut rooms = store.rooms.lock().await;
    if rooms.len() >= 32 || rooms.values().filter(|room| room.owner == owner).count() >= 2 {
        return Err(ApiError(StatusCode::TOO_MANY_REQUESTS));
    }
    let id = random_id();
    let room = Arc::new(Room {
        owner,
        account: who.account,
        expires: Instant::now() + SESSION_AGE,
        publisher: watch::channel(None).0,
        viewers: watch::channel(0).0,
        ended: watch::channel(false).0,
        frames: broadcast::channel(8).0,
    });
    rooms.insert(id.clone(), Arc::clone(&room));
    if let Err(error) = account_lock.commit().await {
        rooms.remove(&id);
        return Err(error.into());
    }
    let registry = Arc::clone(&store.rooms);
    let expired_id = id.clone();
    tokio::spawn(async move {
        let mut publisher = room.publisher.subscribe();
        let mut ended = room.ended.subscribe();
        let offline = async {
            loop {
                if publisher.borrow_and_update().is_none() {
                    if timeout(OFFLINE_AGE, publisher.changed()).await.is_err() {
                        break;
                    }
                } else if publisher.changed().await.is_err() {
                    break;
                }
            }
        };
        tokio::select! {
            _ = tokio::time::sleep(SESSION_AGE) => {},
            _ = offline => {},
            _ = ended.changed() => return,
        }
        let mut rooms = registry.lock().await;
        if let Some(room) = rooms.remove(&expired_id) {
            room.ended.send_replace(true);
        }
    });
    Ok((
        private_headers(),
        Json(LiveBroadcast {
            id,
            account_only: true,
        }),
    ))
}

#[utoipa::path(
    delete, path = "/api/v1/live/{id}", tag = "Live Canvas",
    summary = "End a Live Canvas session",
    security(("device_token" = [])), params(("id" = String, Path, description = "Live Canvas session ID")),
    responses((status = 204, description = "Session ended or absent"), (status = 401, body = crate::openapi::ErrorBody), (status = 404, body = crate::openapi::ErrorBody))
)]
pub(crate) async fn end(
    State(ctx): State<AppContext>,
    Path(id): Path<String>,
    headers: HeaderMap,
) -> Result<StatusCode, ApiError> {
    let owner = authenticate(&ctx.db, &headers).await?.device;
    let store = store(&ctx)?;
    let mut rooms = store.rooms.lock().await;
    if let Some(room) = rooms.get(&id) {
        if room.owner != owner {
            return Err(ApiError(StatusCode::NOT_FOUND));
        }
        room.ended.send_replace(true);
        rooms.remove(&id);
    }
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(
    get, path = "/api/v1/live/{id}", tag = "Live Canvas",
    summary = "Upgrade to a Live Canvas WebSocket",
    params(("id" = String, Path, description = "Live Canvas session ID")),
    description = "After upgrading, send a JSON message with role and token. The host and account-viewer roles use device tokens. Viewers must be another device on the host account. Browser WebSocket requests are rejected. Drawing frames are encrypted binary messages.",
    responses((status = 101, description = "WebSocket upgrade"), (status = 400, description = "Invalid WebSocket handshake"), (status = 403, description = "Browser connection rejected", body = crate::openapi::ErrorBody), (status = 404, body = crate::openapi::ErrorBody), (status = 503, description = "Relay unavailable"))
)]
pub(crate) async fn connect(
    State(ctx): State<AppContext>,
    Path(id): Path<String>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    if headers.contains_key(header::ORIGIN) {
        return Err(ApiError(StatusCode::FORBIDDEN));
    }
    let store = store(&ctx)?;
    let permit = store
        .sockets
        .try_acquire_owned()
        .map_err(|_| ApiError(StatusCode::SERVICE_UNAVAILABLE))?;
    let room = store
        .rooms
        .lock()
        .await
        .get(&id)
        .filter(|room| active(room))
        .cloned()
        .ok_or(ApiError(StatusCode::NOT_FOUND))?;
    Ok(ws
        .max_message_size(MAX_MESSAGE)
        .max_frame_size(MAX_MESSAGE)
        .on_upgrade(move |socket| async move {
            let _permit = permit;
            serve(socket, ctx, room).await;
        }))
}

#[derive(Deserialize)]
struct Join {
    role: String,
    token: String,
}

async fn send(socket: &mut WebSocket, message: Message) -> bool {
    matches!(timeout(IO_TIMEOUT, socket.send(message)).await, Ok(Ok(())))
}

async fn serve(mut socket: WebSocket, ctx: AppContext, room: Arc<Room>) {
    let Ok(Some(Ok(Message::Text(first)))) = timeout(IO_TIMEOUT, socket.recv()).await else {
        return;
    };
    let Ok(join) = serde_json::from_str::<Join>(first.as_str()) else {
        return;
    };
    if !active(&room) {
        send(&mut socket, Message::Text("denied".into())).await;
        return;
    }
    let authorized = match join.role.as_str() {
        "host" | "account-viewer" => {
            let mut headers = HeaderMap::new();
            if let Ok(token) = HeaderValue::from_str(&format!("Bearer {}", join.token)) {
                headers.insert(header::AUTHORIZATION, token);
            }
            timeout(IO_TIMEOUT, authenticate(&ctx.db, &headers))
                .await
                .is_ok_and(|result| {
                    result.is_ok_and(|who| {
                        if join.role == "host" {
                            who.device == room.owner
                        } else {
                            room.account == who.account && who.device != room.owner
                        }
                    })
                })
        }
        _ => false,
    };
    if authorized && active(&room) {
        if join.role == "host" {
            let owner = Uuid::new_v4();
            room.publisher.send_replace(Some(owner));
            host(&mut socket, &room, owner).await;
            room.publisher.send_if_modified(|current| {
                if *current != Some(owner) {
                    return false;
                }
                *current = None;
                true
            });
            return;
        }

        let events = room.frames.subscribe();
        if room.viewers.send_if_modified(|count| {
            if *count >= MAX_SPECTATORS {
                return false;
            }
            *count += 1;
            true
        }) {
            viewer(&mut socket, &room, events).await;
            room.viewers.send_modify(|count| *count -= 1);
            return;
        }
    }
    send(&mut socket, Message::Text("denied".into())).await;
}

async fn host(socket: &mut WebSocket, room: &Room, owner: Uuid) {
    let mut publisher = room.publisher.subscribe();
    let mut ended = room.ended.subscribe();
    let mut viewers = room.viewers.subscribe();
    let mut heartbeat = interval(Duration::from_secs(20));
    loop {
        if *publisher.borrow_and_update() != Some(owner) {
            return;
        }
        if *ended.borrow() {
            send(socket, Message::Text("ended".into())).await;
            return;
        }
        let count = *viewers.borrow_and_update();
        if !send(
            socket,
            Message::Text(json!({"viewers": count}).to_string().into()),
        )
        .await
        {
            return;
        }
        loop {
            tokio::select! {
                _ = ended.changed() => break,
                _ = viewers.changed() => break,
                _ = publisher.changed() => break,
                _ = heartbeat.tick() => {
                    if !send(socket, Message::Ping(Bytes::new())).await { return; }
                }
                input = socket.recv() => match input {
                    Some(Ok(Message::Binary(frame)))
                        if !frame.is_empty() && *publisher.borrow() == Some(owner) => {
                        let _ = room.frames.send(frame);
                    }
                    Some(Ok(Message::Pong(_) | Message::Ping(_))) => {}
                    _ => return,
                },
            }
        }
    }
}

async fn viewer(socket: &mut WebSocket, room: &Room, mut events: broadcast::Receiver<Bytes>) {
    let mut ended = room.ended.subscribe();
    let mut publisher = room.publisher.subscribe();
    let mut heartbeat = interval(Duration::from_secs(20));
    if !send(socket, Message::Text("joined".into())).await {
        return;
    }
    loop {
        if *ended.borrow() {
            send(socket, Message::Text("ended".into())).await;
            return;
        }
        tokio::select! {
            _ = ended.changed() => {},
            _ = publisher.changed() => {
                let offline = publisher.borrow_and_update().is_none();
                // Once the room has ended, dropping the publisher also wakes
                // this branch. Termination takes precedence over host status.
                if offline && !*ended.borrow() &&
                    !send(socket, Message::Text("host-offline".into())).await
                {
                    return;
                }
            }
            _ = heartbeat.tick() => {
                if !send(socket, Message::Ping(Bytes::new())).await { return; }
            }
            event = events.recv() => {
                match event {
                    Ok(frame) => if !send(socket, Message::Binary(frame)).await { return; },
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        events = room.frames.subscribe();
                        if !send(socket, Message::Text("resync".into())).await { return; }
                        room.viewers.send_modify(|_| {});
                    }
                    Err(broadcast::error::RecvError::Closed) => return,
                }
            }
            input = socket.recv() => match input {
                Some(Ok(Message::Pong(_) | Message::Ping(_))) => {}
                _ => return,
            },
        }
    }
}
