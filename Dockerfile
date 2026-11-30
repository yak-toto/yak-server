# ===========================
# 1️⃣ Build Stage (uv)
# ===========================
FROM python:3.15.2-alpine3.24@sha256:0f9552bb28711333da16915ec146f5e6bb44a7fdac9ced15dc17c2e0206346dd AS builder

ARG COMPETITION

# Enforce it's set, or fail the build
RUN [ -n "$COMPETITION" ] || (echo "COMPETITION is required!" && false)

WORKDIR /app/

# Install uv
# Ref: https://docs.astral.sh/uv/guides/integration/docker/#installing-uv
COPY --from=ghcr.io/astral-sh/uv:0.13.10@sha256:a3ea1357342c1a4bf9a0c53a3deb1b55379aefa037338d8113d5771efa01774f /uv /uvx /bin/

# Enable bytecode compilation
ENV UV_COMPILE_BYTECODE=1


# Copy from the cache instead of linking since it's a mounted volume
ENV UV_LINK_MODE=copy

# Install the project's dependencies using the lockfile and settings
RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    --mount=type=bind,source=scripts/build_hooks.py,target=scripts/build_hooks.py \
    uv sync --locked --no-install-project --no-dev

# Then, add the rest of the project source code and install it
# Installing separately from its dependencies allows optimal layer caching
COPY yak_server /app/yak_server
COPY alembic.ini /app/alembic.ini

RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=README.md,target=README.md \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    --mount=type=bind,source=scripts/build_hooks.py,target=scripts/build_hooks.py \
    uv sync --locked --no-dev

# ===========================
# 2️⃣ Runtime Stage (uvicorn)
# ===========================
FROM python:3.15.2-alpine3.24@sha256:0f9552bb28711333da16915ec146f5e6bb44a7fdac9ced15dc17c2e0206346dd AS runtime

ARG COMPETITION

WORKDIR /app

# Copy only what the final image needs to run
COPY --from=builder /app/yak_server /app/yak_server
COPY --from=builder /app/.venv /app/.venv
COPY --from=builder /app/alembic.ini /app/alembic.ini
COPY docker-entrypoint.sh /usr/local/bin

RUN echo "DEBUG=0" >> .env
RUN echo "JWT_EXPIRATION_TIME=1800 # 30 minutes" >> .env
RUN echo "JWT_REFRESH_EXPIRATION_TIME=604800 # 7 days" >> .env
RUN echo "COMPETITION=${COMPETITION}" >> .env
RUN echo "DATA_FOLDER=$(realpath ./yak_server/data/$COMPETITION)" >> .env
RUN echo "COOKIE_SECURE=True" >> .env

# Place executables in the environment at the front of the path
ENV PATH="/app/.venv/bin:$PATH"

# Run as an unprivileged user to reduce the blast radius of a compromise.
RUN addgroup -S yak && adduser -S -G yak -h /app yak \
    && chown -R yak:yak /app
USER yak

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["wget", "--no-verbose", "--tries=1", "--spider", "http://127.0.0.1:8000/api/health/"]

LABEL org.opencontainers.image.source=https://github.com/yak-toto/yak-server

EXPOSE 8000

ENTRYPOINT ["docker-entrypoint.sh"]

CMD ["uvicorn", "--factory", "yak_server:create_app", "--host", "0.0.0.0", "--workers", "4", "--port", "8000", "--timeout-keep-alive", "65", "--proxy-headers"]
