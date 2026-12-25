FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    openssh-client \
    tar \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir \
    "fastapi>=0.115.0" \
    "uvicorn[standard]>=0.32.0" \
    "google-colab-cli>=0.8.0" \
    "keyrings.alt>=5.0.0"

WORKDIR /app
COPY comfy ./comfy
COPY config ./config
COPY scripts ./scripts
COPY remote ./remote
COPY web ./web

RUN chmod +x ./comfy ./scripts/*.sh ./remote/*.sh

EXPOSE 8787 8188

CMD ["uvicorn", "web.app:app", "--host", "0.0.0.0", "--port", "8787", "--workers", "1", "--proxy-headers"]
