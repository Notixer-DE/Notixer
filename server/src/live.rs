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
    sync::{Arc, Weak},
    time::{Duration, Instant},
};
use tokio::{
    sync::{Mutex, Semaphore, broadcast, watch},
    time::{Interval, interval, timeout},
};
use utoipa::ToSchema;
use uuid::Uuid;

const OFFLINE_AGE: Duration = Duration::from_secs(120);
const SESSION_AGE: Duration = Duration::from_secs(2 * 60 * 60);
const IO_TIMEOUT: Duration = Duration::from_secs(5);
const MAX_MESSAGE: usize = 2 * 1024 * 1024;
const MAX_SPECTATORS: usize = 12;
const MAX_RECOVERY_TARGETS: usize = 32;
const MAX_ROOMS_PER_ACCOUNT: usize = 8;
const HEARTBEAT: Duration = Duration::from_secs(20);

type DeviceSignal = watch::Sender<bool>;

#[derive(Clone)]
pub(crate) struct LiveRooms {
    rooms: Arc<Mutex<HashMap<String, Arc<Room>>>>,
    sockets: Arc<Semaphore>,
    devices: Arc<Mutex<HashMap<String, Weak<DeviceSignal>>>>,
}

impl Default for LiveRooms {
    fn default() -> Self {
        Self {
            rooms: Default::default(),
            sockets: Arc::new(Semaphore::new(128)),
            devices: Default::default(),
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
        if let Some(signal) = self
            .devices
            .lock()
            .await
            .remove(device)
            .and_then(|s| s.upgrade())
        {
            signal.send_replace(true);
        }
        self.end_where(|room| room.owner == device).await;
    }

    async fn device_signal(&self, device: String) -> Arc<DeviceSignal> {
        let mut devices = self.devices.lock().await;
        devices.retain(|_, signal| signal.strong_count() != 0);
        if let Some(signal) = devices.get(&device).and_then(Weak::upgrade) {
            return signal;
        }
        let signal = Arc::new(watch::channel(false).0);
        devices.insert(device, Arc::downgrade(&signal));
        signal
    }
}

struct Room {
    owner: String,
    host_name: Option<String>,
    account: String,
    expires: Instant,
    publisher: watch::Sender<Option<(Uuid, bool)>>,
    viewers: watch::Sender<usize>,
    ended: watch::Sender<bool>,
    frames: broadcast::Sender<RelayFrame>,
    recovery: broadcast::Sender<Uuid>,
}

#[derive(Clone)]
struct RelayFrame {
    targets: Option<Arc<[Uuid]>>,
    data: Bytes,
}

impl RelayFrame {
    fn from_host(data: Bytes, targeted_recovery: bool) -> Option<Self> {
        let (targets, offset) = if targeted_recovery {
            match data.first() {
                Some(0) if data.len() > 1 => (None, 1),
                Some(&count) if (1..=MAX_RECOVERY_TARGETS).contains(&(count as usize)) => {
                    let offset = 1 + 16 * count as usize;
                    if data.len() <= offset {
                        return None;
                    }
                    let (ids, _) = data[1..offset].as_chunks::<16>();
                    let targets = ids.iter().copied().map(Uuid::from_bytes).collect();
                    (Some(targets), offset)
                }
                _ => return None,
            }
        } else {
            (None, 0)
        };
        Some(Self {
            targets,
            data: data.slice(offset..),
        })
    }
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
    #[serde(skip_serializing_if = "Option::is_none")]
    host_name: Option<String>,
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
            host_name: room.host_name.clone(),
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
    if rooms
        .values()
        .filter(|room| room.account == who.account)
        .count()
        >= MAX_ROOMS_PER_ACCOUNT
        || rooms.values().filter(|room| room.owner == owner).count() >= 2
    {
        return Err(ApiError(StatusCode::TOO_MANY_REQUESTS));
    }
    let id = random_id();
    let room = Arc::new(Room {
        owner,
        host_name: who.device_name,
        account: who.account,
        expires: Instant::now() + SESSION_AGE,
        publisher: watch::channel(None).0,
        viewers: watch::channel(0).0,
        ended: watch::channel(false).0,
        frames: broadcast::channel(32).0,
        recovery: broadcast::channel(32).0,
    });
    rooms.insert(id.clone(), Arc::clone(&room));
    // Publish while the database account lock still excludes revocation, but
    // let other accounts use the registry during the commit.
    drop(rooms);
    if let Err(error) = account_lock.commit().await {
        store.rooms.lock().await.remove(&id);
        room.ended.send_replace(true);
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
    let permit = Arc::clone(&store.sockets)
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
            serve(socket, ctx, store, room).await;
        }))
}

#[derive(Deserialize)]
struct Join {
    role: String,
    token: String,
    #[serde(default)]
    targeted_recovery: bool,
}

async fn send(socket: &mut WebSocket, message: Message) -> bool {
    matches!(timeout(IO_TIMEOUT, socket.send(message)).await, Ok(Ok(())))
}

async fn serve(mut socket: WebSocket, ctx: AppContext, store: LiveRooms, room: Arc<Room>) {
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
    let mut headers = HeaderMap::new();
    if let Ok(token) = HeaderValue::from_str(&format!("Bearer {}", join.token)) {
        headers.insert(header::AUTHORIZATION, token);
    }
    let authorized = timeout(IO_TIMEOUT, authenticate(&ctx.db, &headers))
        .await
        .ok()
        .and_then(Result::ok)
        .filter(|who| match join.role.as_str() {
            "host" => who.device == room.owner,
            "account-viewer" => room.account == who.account && who.device != room.owner,
            _ => false,
        });
    if let Some(who) = authorized.filter(|_| active(&room)) {
        let signal = store.device_signal(who.device).await;
        let mut presence = Presence::new(&ctx, &headers, signal.subscribe());
        // A revoke can land between the first authorization and registration.
        if !presence.authorized().await || *presence.revoked.borrow() {
            send(&mut socket, Message::Text("denied".into())).await;
            return;
        }
        if join.role == "host" {
            let owner = Uuid::new_v4();
            room.publisher
                .send_replace(Some((owner, join.targeted_recovery)));
            host(
                &mut socket,
                &room,
                owner,
                join.targeted_recovery,
                &mut presence,
            )
            .await;
            room.publisher.send_if_modified(|current| {
                if *current != Some((owner, join.targeted_recovery)) {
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
            viewer(&mut socket, &room, events, &mut presence).await;
            room.viewers.send_modify(|count| *count -= 1);
            return;
        }
    }
    send(&mut socket, Message::Text("denied".into())).await;
}

struct Presence<'a> {
    ctx: &'a AppContext,
    headers: &'a HeaderMap,
    revoked: watch::Receiver<bool>,
    interval: Interval,
    awaiting: Option<Bytes>,
}

impl<'a> Presence<'a> {
    fn new(ctx: &'a AppContext, headers: &'a HeaderMap, revoked: watch::Receiver<bool>) -> Self {
        Self {
            ctx,
            headers,
            revoked,
            interval: interval(HEARTBEAT),
            awaiting: None,
        }
    }

    async fn authorized(&self) -> bool {
        timeout(IO_TIMEOUT, authenticate(&self.ctx.db, self.headers))
            .await
            .is_ok_and(|result| result.is_ok())
    }

    async fn ping(&mut self, socket: &mut WebSocket) -> bool {
        // Recheck the database so revocations from the administration CLI
        // are also observed by the running relay.
        if self.awaiting.is_some() || !self.authorized().await {
            return false;
        }
        let payload = Bytes::copy_from_slice(Uuid::new_v4().as_bytes());
        self.awaiting = Some(payload.clone());
        send(socket, Message::Ping(payload)).await
    }

    fn pong(&mut self, payload: Bytes) {
        if self.awaiting.as_ref() == Some(&payload) {
            self.awaiting = None;
        }
    }
}

async fn host(
    socket: &mut WebSocket,
    room: &Room,
    owner: Uuid,
    targeted: bool,
    presence: &mut Presence<'_>,
) {
    let mut publisher = room.publisher.subscribe();
    let mut ended = room.ended.subscribe();
    let mut viewers = room.viewers.subscribe();
    let mut recovery = room.recovery.subscribe();
    let mut initial = true;
    loop {
        if *publisher.borrow_and_update() != Some((owner, targeted)) {
            return;
        }
        if *ended.borrow() || *presence.revoked.borrow() {
            send(socket, Message::Text("ended".into())).await;
            return;
        }
        let count = *viewers.borrow_and_update();
        let control = if targeted {
            json!({"viewers": count, "targeted": true, "refresh": initial && count > 0})
        } else {
            json!({"viewers": count})
        };
        initial = false;
        if !send(socket, Message::Text(control.to_string().into())).await {
            return;
        }
        loop {
            tokio::select! {
                _ = ended.changed() => break,
                _ = presence.revoked.changed() => break,
                _ = viewers.changed() => break,
                _ = publisher.changed() => break,
                request = recovery.recv(), if targeted => {
                    let viewer = match request {
                        Ok(id) => id.simple().to_string(),
                        Err(broadcast::error::RecvError::Lagged(_)) => {
                            recovery = room.recovery.subscribe();
                            "all".to_string()
                        }
                        Err(broadcast::error::RecvError::Closed) => return,
                    };
                    let control = json!({"recovery": viewer});
                    if !send(socket, Message::Text(control.to_string().into())).await { return; }
                }
                _ = presence.interval.tick() => {
                    if !presence.ping(socket).await { return; }
                }
                input = socket.recv() => match input {
                    Some(Ok(Message::Binary(frame)))
                        if !frame.is_empty() && *publisher.borrow() == Some((owner, targeted)) => {
                        if let Some(frame) = RelayFrame::from_host(frame, targeted) {
                            let _ = room.frames.send(frame);
                        }
                    }
                    Some(Ok(Message::Pong(payload))) => presence.pong(payload),
                    Some(Ok(Message::Ping(_))) => {}
                    _ => return,
                },
            }
        }
    }
}

async fn viewer(
    socket: &mut WebSocket,
    room: &Room,
    mut events: broadcast::Receiver<RelayFrame>,
    presence: &mut Presence<'_>,
) {
    let mut ended = room.ended.subscribe();
    let mut publisher = room.publisher.subscribe();
    let id = Uuid::new_v4();
    if !send(socket, Message::Text("joined".into())).await {
        return;
    }
    let _ = room.recovery.send(id);
    loop {
        if *ended.borrow() || *presence.revoked.borrow() {
            send(socket, Message::Text("ended".into())).await;
            return;
        }
        tokio::select! {
            _ = ended.changed() => {},
            _ = presence.revoked.changed() => {},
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
            _ = presence.interval.tick() => {
                if !presence.ping(socket).await { return; }
            }
            event = events.recv() => {
                match event {
                    Ok(frame) => {
                        if frame.targets.as_deref().is_none_or(|targets| targets.contains(&id)) &&
                            !send(socket, Message::Binary(frame.data)).await { return; }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        events = room.frames.subscribe();
                        if !send(socket, Message::Text("resync".into())).await { return; }
                        if publisher.borrow().is_some_and(|(_, targeted)| targeted) {
                            let _ = room.recovery.send(id);
                        } else {
                            room.viewers.send_modify(|_| {});
                        }
                    }
                    Err(broadcast::error::RecvError::Closed) => return,
                }
            }
            input = socket.recv() => match input {
                Some(Ok(Message::Pong(payload))) => presence.pong(payload),
                Some(Ok(Message::Ping(_))) => {}
                _ => return,
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn revocation_notifies_all_connections_of_the_device() {
        let rooms = LiveRooms::default();
        let first = rooms.device_signal("device-a".into()).await;
        let second = rooms.device_signal("device-a".into()).await;
        let other = rooms.device_signal("device-b".into()).await;
        let mut first_socket = first.subscribe();
        let mut second_socket = second.subscribe();
        let other_socket = other.subscribe();

        rooms.end_device("device-a").await;

        assert!(*first_socket.borrow_and_update());
        assert!(*second_socket.borrow_and_update());
        assert!(!*other_socket.borrow());
        let reauthorized = rooms.device_signal("device-a".into()).await;
        assert!(!*reauthorized.borrow());
    }
}
