use async_trait::async_trait;
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::{DefaultBodyLimit, Request},
    http::{HeaderMap, Method, StatusCode, Uri, header, uri::Authority},
    middleware,
    response::{IntoResponse, Redirect},
    routing::get,
};
use loco_rs::{
    Result,
    app::{AppContext, Hooks},
    bgworker::Queue,
    boot::{BootResult, StartMode, create_app},
    config::Config,
    controller::AppRoutes,
    environment::Environment,
    task::Tasks,
};
use std::{path::Path, sync::Arc, time::Duration};
use tokio::{sync::Semaphore, time::timeout};

pub struct App;

const BODY_TIMEOUT: Duration = Duration::from_secs(10);
const AUTH_TIMEOUT: Duration = Duration::from_secs(3);
const PUBLIC_BODY_LIMIT: usize = 16 * 1024;

enum BodyAccess {
    Public,
    Device,
    Admin,
}

fn body_access(method: &Method, path: &str) -> Option<BodyAccess> {
    match (method, path) {
        (&Method::POST, "/admin/api/login" | "/api/v1/pairing/redeem") => Some(BodyAccess::Public),
        (&Method::POST, "/api/v1/blobs/missing" | "/api/v1/commits")
        | (&Method::PUT, "/api/v1/key-check") => Some(BodyAccess::Device),
        (&Method::PUT, path) if path.starts_with("/api/v1/blobs/") => Some(BodyAccess::Device),
        (&Method::POST, "/admin/api/change-password") => Some(BodyAccess::Admin),
        (&Method::POST, path)
            if path.starts_with("/admin/api/accounts/") && path.ends_with("/pairing") =>
        {
            Some(BodyAccess::Admin)
        }
        _ => None,
    }
}

pub(crate) fn forwarded_proto(headers: &HeaderMap) -> Option<&'static str> {
    let value = headers.get("x-forwarded-proto")?.to_str().ok()?;
    let external = value.split(',').next()?.trim();
    if external.eq_ignore_ascii_case("https") {
        Some("https")
    } else if external.eq_ignore_ascii_case("http") {
        Some("http")
    } else {
        None
    }
}

fn admin_origin_allowed(request: &Request) -> bool {
    let headers = request.headers();
    if headers
        .get("sec-fetch-site")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|site| {
            site.eq_ignore_ascii_case("same-site") || site.eq_ignore_ascii_case("cross-site")
        })
    {
        return false;
    }
    let Some(origin) = headers.get(header::ORIGIN) else {
        // Non-browser clients omit Origin. Browser requests still carry
        // Fetch Metadata or the Origin header on mutating operations.
        return true;
    };
    if headers.get_all(header::ORIGIN).iter().count() != 1 {
        return false;
    }
    let Ok(origin) = origin.to_str().unwrap_or_default().parse::<Uri>() else {
        return false;
    };
    let scheme = forwarded_proto(headers)
        .or_else(|| request.uri().scheme_str())
        .unwrap_or("http");
    if origin.scheme_str() != Some(scheme) || origin.path() != "/" || origin.query().is_some() {
        return false;
    }
    let expected = headers
        .get(header::HOST)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<Authority>().ok())
        .or_else(|| request.uri().authority().cloned());
    let (Some(expected), Some(actual)) = (expected, origin.authority()) else {
        return false;
    };
    let default_port = if scheme == "https" { 443 } else { 80 };
    !actual.as_str().contains('@')
        && expected.host().eq_ignore_ascii_case(actual.host())
        && expected.port_u16().unwrap_or(default_port) == actual.port_u16().unwrap_or(default_port)
}

async fn body_auth_error(
    access: &BodyAccess,
    ctx: &AppContext,
    headers: &HeaderMap,
) -> Option<axum::response::Response> {
    match access {
        BodyAccess::Device => crate::api::authenticate(&ctx.db, headers)
            .await
            .err()
            .map(IntoResponse::into_response),
        BodyAccess::Admin => crate::admin::authenticate_admin(&ctx.db, headers)
            .await
            .err()
            .map(IntoResponse::into_response),
        BodyAccess::Public => None,
    }
}

#[async_trait]
impl Hooks for App {
    fn app_name() -> &'static str {
        "noter-server"
    }

    async fn boot(mode: StartMode, env: &Environment, config: Config) -> Result<BootResult> {
        create_app::<Self, crate::migration::Migrator>(mode, env, config).await
    }

    fn routes(_ctx: &AppContext) -> AppRoutes {
        AppRoutes::empty()
            .add_route(crate::api::routes().routes)
            .add_route(crate::admin::routes().routes)
    }

    async fn after_context(ctx: AppContext) -> Result<AppContext> {
        let storage = crate::api::BlobStore::from_env().await?;
        ctx.shared_store.insert(storage);
        ctx.shared_store.insert(crate::live::LiveRooms::default());
        Ok(ctx)
    }

    async fn after_routes(router: Router, ctx: &AppContext) -> Result<Router> {
        let permits = Arc::new(Semaphore::new(64));
        let public_bodies = Arc::new(Semaphore::new(8));
        let protected_bodies = Arc::new(Semaphore::new(16));
        let auth_permits = Arc::new(Semaphore::new(8));
        if let Some(store) = ctx.shared_store.get::<crate::api::BlobStore>() {
            crate::blob_cleanup::start(ctx.db.clone(), store.root.clone());
        }
        let ctx = ctx.clone();
        // Loco normalizes its route paths, dropping a trailing slash.
        Ok(router
            .route("/admin/", get(|| async { Redirect::permanent("/admin") }))
            .layer(DefaultBodyLimit::max(crate::api::MAX_BLOCK))
            .layer(middleware::from_fn(
                move |mut request: Request, next: middleware::Next| {
                    let permits = permits.clone();
                    let public_bodies = public_bodies.clone();
                    let protected_bodies = protected_bodies.clone();
                    let auth_permits = auth_permits.clone();
                    let ctx = ctx.clone();
                    async move {
                        let admin_api = request.uri().path().starts_with("/admin/api/");
                        if admin_api
                            && !matches!(
                                *request.method(),
                                Method::GET | Method::HEAD | Method::OPTIONS
                            )
                            && !admin_origin_allowed(&request)
                        {
                            return StatusCode::FORBIDDEN.into_response();
                        }
                        let mut _body_permit = None;
                        if let Some(access) = body_access(request.method(), request.uri().path()) {
                            let public = matches!(access, BodyAccess::Public);
                            if !public {
                                let Ok(_authorization) = auth_permits.try_acquire_owned() else {
                                    return StatusCode::SERVICE_UNAVAILABLE.into_response();
                                };
                                match timeout(
                                    AUTH_TIMEOUT,
                                    body_auth_error(&access, &ctx, request.headers()),
                                )
                                .await
                                {
                                    Ok(None) => {}
                                    Ok(Some(response)) => return response,
                                    Err(_) => {
                                        return StatusCode::SERVICE_UNAVAILABLE.into_response();
                                    }
                                }
                            }
                            let (body_slots, limit) = if public {
                                (public_bodies, PUBLIC_BODY_LIMIT)
                            } else {
                                (protected_bodies, crate::api::MAX_BLOCK)
                            };
                            let Ok(body_permit) = body_slots.try_acquire_owned() else {
                                return StatusCode::TOO_MANY_REQUESTS.into_response();
                            };
                            _body_permit = Some(body_permit);
                            let (parts, body) = request.into_parts();
                            let body = match timeout(BODY_TIMEOUT, to_bytes(body, limit)).await {
                                Ok(Ok(bytes)) => bytes,
                                Ok(Err(_)) => return StatusCode::PAYLOAD_TOO_LARGE.into_response(),
                                Err(_) => return StatusCode::REQUEST_TIMEOUT.into_response(),
                            };
                            request = Request::from_parts(parts, Body::from(body));
                        }
                        let Ok(_permit) = permits.try_acquire_owned() else {
                            return StatusCode::SERVICE_UNAVAILABLE.into_response();
                        };
                        let mut response = next.run(request).await;
                        if admin_api {
                            response
                                .headers_mut()
                                .insert(header::CACHE_CONTROL, "no-store".parse().unwrap());
                        }
                        response
                    }
                },
            )))
    }

    async fn connect_workers(_ctx: &AppContext, _queue: &Queue) -> Result<()> {
        Ok(())
    }
    fn register_tasks(_tasks: &mut Tasks) {}
    async fn truncate(_ctx: &AppContext) -> Result<()> {
        Err(loco_rs::Error::Message(
            "Automatic truncation is disabled".into(),
        ))
    }
    async fn seed(_ctx: &AppContext, _path: &Path) -> Result<()> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browser_origin_matches_the_external_authority() {
        let mut request = Request::builder()
            .uri("/admin/api/logout")
            .header(header::HOST, "sync.example.test")
            .header("x-forwarded-proto", " HTTPS, http ")
            .header(header::ORIGIN, "https://sync.example.test:443")
            .body(Body::empty())
            .unwrap();
        assert_eq!(forwarded_proto(request.headers()), Some("https"));
        assert!(admin_origin_allowed(&request));
        request.headers_mut().remove(header::ORIGIN);
        assert!(admin_origin_allowed(&request));
        request.headers_mut().insert(
            header::ORIGIN,
            "https://unrelated.example.test".parse().unwrap(),
        );
        assert!(!admin_origin_allowed(&request));
    }
}
