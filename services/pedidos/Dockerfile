FROM python:3.13.18-slim-trixie@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

WORKDIR /srv
COPY requirements.txt .
# Security fixes for zlib1g, libzstd1, OpenSSL, glibc and shadow (Debian), only those packages.
# Package versions are deliberately not pinned: --only-upgrade pulls in security
# patches, and a pinned version breaks when the repository drops it.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends --only-upgrade zlib1g libzstd1 libssl3t64 openssl openssl-provider-legacy libc6 libc-bin passwd login.defs \
 && rm -rf /var/lib/apt/lists/*
# pip is removed after installing: its bundled copies of msgpack, urllib3 and
# setuptools carried HIGH vulnerabilities, and the running service never needs pip.
RUN pip install --require-hashes -r requirements.txt \
 && pip uninstall -y pip
COPY app ./app

USER 10001:10001

CMD ["python", "-m", "uvicorn", "app.main:create_app", "--factory"]
