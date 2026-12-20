# syntax=docker/dockerfile:1
# Multi-stage build for cloud-news (news.j1hoon.store)
# Stage 1 builds the React/Vite dashboard with a 512MB Node heap cap for AMD Micro (1GB RAM + 2GB Swap) safety.
# Stage 2 runs FastAPI + lightweight crawler as a non-root user within a 256MB runtime memory limit.

FROM node:22.14-alpine AS web-builder
WORKDIR /web

ENV NODE_OPTIONS="--max-old-space-size=512"
ENV CI=true

COPY web/package.json web/package-lock.json* ./
RUN if [ -f package-lock.json ]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi

COPY web/ ./
RUN npm run build


FROM python:3.12.9-slim AS runtime
WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    TZ=Asia/Seoul \
    DB_PATH=/data/cloud_news.db \
    STATIC_DIR=/app/static

RUN apt-get update \
    && apt-get install -y --no-install-recommends tzdata ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --shell /usr/sbin/nologin --uid 10001 appuser \
    && mkdir -p /data /app/static \
    && chown -R appuser:appuser /data /app

COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY --chown=appuser:appuser app/ /app/app/
COPY --chown=appuser:appuser tests/ /app/tests/
COPY --from=web-builder --chown=appuser:appuser /web/dist/ /app/static/

USER appuser

VOLUME ["/data"]
EXPOSE 8080

HEALTHCHECK --interval=60s --timeout=10s --start-period=20s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=5)" || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "1", "--proxy-headers"]
