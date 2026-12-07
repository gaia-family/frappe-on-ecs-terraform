#!/bin/bash
#
# Runs in the "migrate" container at the start of every task. Every other app
# container waits for it to exit 0, so a failed migration stops the task and
# the ECS circuit breaker rolls the deploy back.
#
# Safe to run on every start: it only creates the site the first time.
# With more than one task, add a lock (for example Redis SET NX) around it.

set -euo pipefail

: "${SITE_NAME:?}" "${DB_HOST:?}" "${DB_ROOT_USER:?}" "${DB_ROOT_PASSWORD:?}"
: "${REDIS_URL:?}" "${ADMIN_PASSWORD:?}"

BENCH=/home/frappe/frappe-bench
cd "$BENCH"

# Old tasks keep reading sites/ from EFS during a rolling deploy. Frappe's own
# writers truncate a config file before writing it, so a request landing in
# that window sees an empty config. Write to a temp file and rename instead.
write_json() {
  local file=$1 filter=$2
  shift 2
  [ -f "$file" ] || echo '{}' >"$file"
  local tmp
  tmp=$(mktemp "$file.XXXXXX")
  jq "$@" "$filter" "$file" >"$tmp"
  chmod 664 "$tmp"
  mv "$tmp" "$file"
}

echo "Linking image assets into sites/"
ln -sfn "$BENCH/assets" sites/assets

cp apps.txt sites/apps.txt.tmp && mv sites/apps.txt.tmp sites/apps.txt

echo "Writing common_site_config.json"
# $db_host etc. are jq variables, so the filter is single-quoted on purpose.
# shellcheck disable=SC2016
write_json sites/common_site_config.json \
  '. + {
    db_host: $db_host,
    db_port: ($db_port | tonumber),
    redis_cache: $redis,
    redis_queue: $redis,
    redis_socketio: $redis,
    socketio_port: 9000
  }' \
  --arg db_host "$DB_HOST" \
  --arg db_port "${DB_PORT:-3306}" \
  --arg redis "$REDIS_URL"

if [ ! -f "sites/$SITE_NAME/site_config.json" ]; then
  echo "Creating site $SITE_NAME (first boot only)"
  # RDS has no SUPER privilege and the app connects over TCP from another
  # host, so the site's DB user must be allowed from any host.
  bench new-site "$SITE_NAME" \
    --db-root-username "$DB_ROOT_USER" \
    --db-root-password "$DB_ROOT_PASSWORD" \
    --admin-password "$ADMIN_PASSWORD" \
    --mariadb-user-host-login-scope='%'
  # New sites start with the scheduler off.
  bench --site "$SITE_NAME" enable-scheduler
fi

# shellcheck disable=SC2016
write_json "sites/$SITE_NAME/site_config.json" \
  '. + {host_name: $host_name}' \
  --arg host_name "https://$SITE_NAME"

# Install every app in the image the site doesn't have yet: all of them on
# first boot, and an app added to apps.json later on the next deploy.
# apps.txt is in install order, so dependencies (erpnext) come before the
# apps that need them (hrms).
installed=$(bench --site "$SITE_NAME" list-apps --format json | jq -r --arg site "$SITE_NAME" '.[$site][]')
# bench writes apps.txt without a final newline; the || keeps the last app.
while read -r app || [ -n "$app" ]; do
  if ! grep -qx "$app" <<<"$installed"; then
    echo "Installing $app"
    bench --site "$SITE_NAME" install-app "$app"
  fi
done <apps.txt

echo "Migrating"
start=$(date +%s)
bench --site "$SITE_NAME" migrate
echo "Migrated in $(($(date +%s) - start))s"

bench --site "$SITE_NAME" clear-cache
