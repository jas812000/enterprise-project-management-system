ARG STUNNEL_BASE_IMAGE=debian:bookworm-slim
FROM ${STUNNEL_BASE_IMAGE}
RUN apt-get update \
    && apt-get install -y --no-install-recommends stunnel4 openssl \
    && rm -rf /var/lib/apt/lists/*
COPY stunnel.conf /etc/stunnel/epms.conf
USER 65534:65534
HEALTHCHECK --interval=30s --timeout=10s --start-period=15s --retries=3 \
    CMD printf 'zPING\000' | openssl s_client -quiet -connect 127.0.0.1:3311 \
        -CAfile /run/epms/server.crt -verify_ip 127.0.0.1 -verify_return_error 2>/dev/null \
        | grep -aq '^PONG'
ENTRYPOINT ["/usr/bin/stunnel4", "/etc/stunnel/epms.conf"]
