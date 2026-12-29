# Frontend image: static site served by Nginx as a non-root user on port 8080.
# Build context: frontend/
#
# Test run (read-only FS, no capabilities, no privilege escalation).
# conf.d is tmpfs because the template step writes the rendered config there:
#   docker run --rm -d --name estore-fe `
#     --read-only --cap-drop ALL --security-opt no-new-privileges `
#     --tmpfs /tmp --tmpfs /etc/nginx/conf.d:uid=101,gid=101,mode=0755 `
#     -e API_BASE_URL=$env:API_BASE_URL `
#     -e PRODUCTS_UPSTREAM=$env:PRODUCTS_UPSTREAM `
#     -e ORDERS_UPSTREAM=$env:ORDERS_UPSTREAM `
#     -e COGNITO_UPSTREAM=$env:COGNITO_UPSTREAM `
#     -e COGNITO_USER_POOL_ID=$env:COGNITO_USER_POOL_ID `
#     -e COGNITO_CLIENT_ID=$env:COGNITO_CLIENT_ID `
#     -e COGNITO_ENDPOINT=$env:COGNITO_ENDPOINT `
#     -e TRUSTED_PROXY_CIDR=$env:TRUSTED_PROXY_CIDR `
#     -p 127.0.0.1:8080:8080 estore-frontend:0.1.0
# Official Nginx image (mainline 1.31.11), pinned by digest. The unprivileged
# variant has no 1.31.9+ build, and those releases carry security fixes, so the
# non-root setup is done in this file (see the RUN below).
FROM nginx:1.31.11-alpine@sha256:25a0ee122bb000ec1286aa01f6dd34c8e01fb1a2c730e723398c513093cdc2c8

# Security fixes: upgrade only the Alpine packages that carry HIGH/CRITICAL
# vulnerabilities with a fix available. Needs root; the final USER 101 below
# brings the container back to non-root.
# nosemgrep: dockerfile.security.last-user-is-root.last-user-is-root -- root only for apk; the last USER (101) is non-root
USER root
# Package versions are deliberately not pinned: --upgrade pulls in security
# patches, and a pinned version breaks when the repository drops it.
# hadolint ignore=DL3018
RUN apk add --no-cache --upgrade brotli-libs curl libcurl libexpat libxml2 libxslt musl musl-utils zlib busybox busybox-binsh ssl_client

# The official image runs as root and keeps its PID file and temp directories
# where only root can write. To run as non-root: remove the "user" line, move
# the PID file and the temp directories under /tmp (a writable volume at run
# time) and drop the stock site (it listens on port 80). Each change is checked
# afterwards, so a future base image with a different nginx.conf fails the
# build instead of silently breaking the non-root setup.
RUN set -eu; \
    printf '%s\n' \
      '    client_body_temp_path /tmp/client_temp;' \
      '    proxy_temp_path /tmp/proxy_temp;' \
      '    fastcgi_temp_path /tmp/fastcgi_temp;' \
      '    uwsgi_temp_path /tmp/uwsgi_temp;' \
      '    scgi_temp_path /tmp/scgi_temp;' > /tmp/temp-paths.conf; \
    sed -i -e '/^user  nginx;$/d' \
           -e 's|^pid        /run/nginx\.pid;$|pid        /tmp/nginx.pid;|' \
           -e '/^http {$/r /tmp/temp-paths.conf' /etc/nginx/nginx.conf; \
    rm -f /tmp/temp-paths.conf /etc/nginx/conf.d/default.conf; \
    if grep -q '^user ' /etc/nginx/nginx.conf; then exit 1; fi; \
    grep -q '^pid        /tmp/nginx\.pid;$' /etc/nginx/nginx.conf; \
    grep -q '^    client_body_temp_path /tmp/client_temp;$' /etc/nginx/nginx.conf

# Makes the entrypoint fill NGINX_LOCAL_RESOLVERS from /etc/resolv.conf, used by
# the resolver line in the Nginx template.
ENV NGINX_ENTRYPOINT_LOCAL_RESOLVERS=1

# Only these variables are substituted in templates (addresses, not secrets):
# the public API path, the internal service addresses and the address range of
# the proxy in front of Nginx.
ENV NGINX_ENVSUBST_FILTER=^(NGINX_LOCAL_RESOLVERS|API_BASE_URL|PRODUCTS_UPSTREAM|ORDERS_UPSTREAM|COGNITO_UPSTREAM|COGNITO_USER_POOL_ID|COGNITO_CLIENT_ID|COGNITO_ENDPOINT|TRUSTED_PROXY_CIDR)$

# Site files (explicit list: nothing else from the context enters the image).
COPY --chown=root:root *.html LICENSE.txt /usr/share/nginx/html/
COPY --chown=root:root css/ /usr/share/nginx/html/css/
COPY --chown=root:root img/ /usr/share/nginx/html/img/
COPY --chown=root:root js/ /usr/share/nginx/html/js/
COPY --chown=root:root lib/ /usr/share/nginx/html/lib/

# Templates rendered at start into /etc/nginx/conf.d:
#   default.conf.template -> conf.d/default.conf
#   config.js.template    -> conf.d/config.js (served at /config.js)
COPY --chown=root:root nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY --chown=root:root config.js /etc/nginx/templates/config.js.template

EXPOSE 8080
# Explicit non-root user (nginx, uid 101, created by the base image). Stating
# it here lets image scanners (Trivy DS-0002) see it.
USER 101
