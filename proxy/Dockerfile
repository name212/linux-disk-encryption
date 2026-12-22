ARG NGINX_IMAGE=nginx:alpine
ARG NGINX_TAG=alpine

FROM ${NGINX_IMAGE}

RUN cat << 'EOF' > /usr/local/bin/entrypoint.sh
#!/bin/sh
set -eu

# 1. check vars
if [ -z "${TANG_PROXY_ADDR:-}" ]; then
    echo "ERROR: TANG_PROXY_ADDR is not set (expected IP:PORT, e.g. 192.168.1.250:7500)" >&2
    exit 1
fi

if [ -z "${TANG_ALLOWED_IPS:-}" ]; then
    echo "ERROR: TANG_ALLOWED_IPS is not set (expected client IP or CIDR, e.g. 192.168.1.100)" >&2
    exit 1
fi

TANG_UPSTREAM="${TANG_UPSTREAM:-172.31.255.254:80}"

# 2. IPv4:PORT validation for TANG_PROXY_ADDR
if ! printf '%s' "$TANG_PROXY_ADDR" | grep -Eq '^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?):([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$'; then
    echo "ERROR: TANG_PROXY_ADDR ('$TANG_PROXY_ADDR') must be a valid IPv4:PORT" >&2
    exit 1
fi

# 3. list of IPv4/subnets separated by comma validation for TANG_ALLOWED_IPS
case "$TANG_ALLOWED_IPS" in
    *,)
        echo "ERROR: TANG_ALLOWED_IPS ('$TANG_ALLOWED_IPS') must not end with a comma" >&2
        exit 1
        ;;
esac

ALLOW_DIRECTIVES=""
OLD_IFS="$IFS"
IFS=','
set -f
for raw_ip in $TANG_ALLOWED_IPS; do
    # trim spaces
    ip="$(printf '%s' "$raw_ip" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ -z "$ip" ]; then
        echo "ERROR: TANG_ALLOWED_IPS ('$TANG_ALLOWED_IPS') contains an empty entry" >&2
        exit 1
    fi
    if ! printf '%s' "$ip" | grep -Eq '^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)(/([0-9]|[1-2][0-9]|3[0-2]))?$'; then
        echo "ERROR: Invalid IPv4 or CIDR '$ip' in TANG_ALLOWED_IPS ('$TANG_ALLOWED_IPS')" >&2
        exit 1
    fi
    ALLOW_DIRECTIVES="${ALLOW_DIRECTIVES}        allow ${ip};
"
done
set +f
IFS="$OLD_IFS"

if [ -z "$ALLOW_DIRECTIVES" ]; then
    echo "ERROR: TANG_ALLOWED_IPS ('$TANG_ALLOWED_IPS') must contain at least one valid IPv4 or CIDR" >&2
    exit 1
fi

# 4. HOST:PORT validation for TANG_UPSTREAM
if ! printf '%s' "$TANG_UPSTREAM" | grep -Eq '^[a-zA-Z0-9.-]+:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$'; then
    echo "ERROR: TANG_UPSTREAM ('$TANG_UPSTREAM') must be a valid HOST:PORT" >&2
    exit 1
fi

CONF_FILE="/tmp/tang-proxy.conf"

# 5. Nginx config in tmpfs
cat << NGINX_EOF > "$CONF_FILE"
worker_processes 1;
pid /tmp/nginx.pid;
error_log /dev/stderr warn;

events {
    worker_connections 64;
}

http {
    access_log /dev/stdout;

    client_body_temp_path /tmp/client_temp;
    proxy_temp_path       /tmp/proxy_temp;
    fastcgi_temp_path     /tmp/fastcgi_temp;
    uwsgi_temp_path       /tmp/uwsgi_temp;
    scgi_temp_path        /tmp/scgi_temp;

    server {
        listen ${TANG_PROXY_ADDR};

${ALLOW_DIRECTIVES}        deny all;

        location / {
            proxy_pass http://${TANG_UPSTREAM};
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
        }
    }
}
NGINX_EOF

chmod 400 "$CONF_FILE"

# 6. run nginx from (101:101)
exec nginx -c "$CONF_FILE" -g 'daemon off;'
EOF

RUN chmod 555 /usr/local/bin/entrypoint.sh

USER 101:101

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
