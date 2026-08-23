# syntax=docker/dockerfile:1
# ---------------------------------------------------------------------------
# scxml_http_engine — HTTP engine for the scxml-orchestrator runtime.
#
# Build context: scxml-workspace/ (parent of both scxml-http-server and
#                scxml-orchestrator) so the local orchestrator path dep
#                resolves without falling back to GitHub.
#
# Multi-stage build:
#   Stage 1 (builder): fetch deps, compile, and assemble a Mix release.
#   Stage 2 (dev):     hot-reload target with Docker Compose Watch.
#   Stage 3 (runtime): minimal runtime image hosting only the release.
#
# Usage (docker-compose sets context correctly):
#   docker compose up --watch
#
# Endpoint:  GET  /healthz  (liveness)
# ---------------------------------------------------------------------------

# --- Builder ---------------------------------------------------------------
FROM hexpm/elixir:1.20.3-erlang-28.5.0.5-debian-bookworm-20260803-slim AS builder

# Create a non-root user so deps/_build/release land in its home.
RUN useradd --create-home --uid 1000 scxml_engine
WORKDIR /app
RUN chown scxml_engine:scxml_engine /app
USER scxml_engine

# The builder needs the OS toolchain: git (for any transitive deps that
# need it) and build-essential (in case a transitive dep compiles NIFs /
# native code). Install as root before switching users.
USER root
RUN apt-get update && \
    apt-get install -y --no-install-recommends git build-essential && \
    rm -rf /var/lib/apt/lists/*
USER scxml_engine

# Hex + rebar package managers.
RUN mix local.hex --force && \
    mix local.rebar --force

# Copy the local scxml-orchestrator sibling so mix deps.get resolves
# the path: "../scxml-orchestrator" dependency (relative to /app)
# instead of falling back to GitHub.
COPY --chown=scxml_engine:scxml_engine scxml-orchestrator /scxml-orchestrator

# Copy the server's mix.exs and mix.lock, then fetch deps.
# The local orchestrator path is now available at /scxml-orchestrator.
COPY --chown=scxml_engine:scxml_engine scxml-http-server/mix.exs scxml-http-server/mix.lock ./
RUN mix deps.get --only prod
RUN mix deps.compile

# Copy the remaining project sources and config.
COPY --chown=scxml_engine:scxml_engine scxml-http-server/lib ./lib
COPY --chown=scxml_engine:scxml_engine scxml-http-server/config ./config
COPY --chown=scxml_engine:scxml_engine scxml-http-server/.formatter.exs ./.formatter.exs

# Build the release (MIX_ENV=prod).
ENV MIX_ENV=prod
RUN mix release scxml_http_engine

# --- Dev target (hot-reload with Docker Compose Watch) ---------------------
FROM builder AS dev

# Switch to dev mode so the CodeReloader plug triggers recompilation.
ENV MIX_ENV=dev

# Fetch all deps (including dev/test groups) and recompile.
RUN mix deps.get && mix compile

EXPOSE 4000

# Keep the BEAM VM alive — the CodeReloader plug recompiles synced sources
# on each request so there is no need to restart the container.
CMD ["mix", "run", "--no-halt"]

# --- Runtime ---------------------------------------------------------------
FROM debian:bookworm-slim AS runtime

# UTF-8 locale so the ERTS uses utf8 native name encoding (avoids the
# "native name encoding of latin1" warning and keeps filenames/IO sane).
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

# Release bundles the Erlang runtime, but still needs a few OS libraries
# (iproute2 not required; minimal set for BEAM on glibc).
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      libstdc++6 \
      openssl \
      libncurses6 \
      locales \
    && locale-gen C.UTF-8 \
    && rm -rf /var/lib/apt/lists/*

# Non-root runtime user.
RUN useradd --create-home --uid 1000 scxml_engine
WORKDIR /app

COPY --from=builder --chown=scxml_engine:scxml_engine /app/_build/prod/rel/scxml_http_engine ./rel

USER scxml_engine

# The HTTP listener port.
ENV SCXML_HTTP_ENGINE_PORT=4000
EXPOSE 4000

# `start` launches the app (blocking); `eval` can run arbitrary code.
CMD ["/app/rel/bin/scxml_http_engine", "start"]
