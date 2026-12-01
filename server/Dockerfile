FROM node:24-bookworm-slim AS admin-ui
WORKDIR /admin-ui
COPY admin-ui/package.json admin-ui/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY admin-ui/ ./
RUN npm run build

FROM rust:1.99-bookworm AS builder
WORKDIR /build
COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY schema.sql ./
COPY --from=admin-ui /admin-ui/dist ./admin-ui/dist
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/build/target \
    cargo build --release --locked \
    && cp target/release/noter-server /noter-server

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 noter && useradd --uid 10001 --gid noter --no-create-home noter \
    && mkdir -p /app/data/blobs && chown -R noter:noter /app
WORKDIR /app
COPY --from=builder /noter-server /usr/local/libexec/noter-server
COPY --chmod=0755 docker-entrypoint.sh /usr/local/bin/notixer-server
RUN ln -s notixer-server /usr/local/bin/noter-server
COPY config ./config
USER noter
ENV BLOB_DIR=/app/data/blobs
EXPOSE 5150
ENTRYPOINT ["notixer-server"]
CMD ["start", "--environment", "production"]
