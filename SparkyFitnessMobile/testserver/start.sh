#!/usr/bin/env bash
# Starts a throwaway SparkyFitness server with a mock AI service and one test
# user, for trying the app in a simulator. Needs PostgreSQL, Node and an
# installed workspace (pnpm install --filter "sparkyfitnessserver...").
# Everything it makes lives in $SPARKY_TEST_DIR and is gone when that folder is
# deleted. The simulator has to trust $SPARKY_TEST_DIR/cert.pem:
#   xcrun simctl keychain booted add-root-cert "$SPARKY_TEST_DIR/cert.pem"
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
dir="${SPARKY_TEST_DIR:-$(mktemp -d)}"
port="${SPARKY_TEST_PORT:-3910}"
https="${SPARKY_TEST_HTTPS_PORT:-3911}"
pgport="${SPARKY_TEST_PGPORT:-55432}"
url="https://localhost:$https"
mkdir -p "$dir"

# PostgreSQL refuses to run as root, as in a container.
pg() { "$@"; }
if [ "$(id -u)" = 0 ]; then
  chown postgres "$dir"
  pg() { (cd / && runuser -u postgres -- env PATH="$PATH" "$@"); }
fi

pg initdb -D "$dir/pg" -U sparky --auth=trust -E UTF8 >"$dir/initdb.log"
pg pg_ctl -D "$dir/pg" -w -l "$dir/pg.log" \
  -o "-p $pgport -c listen_addresses=127.0.0.1 -k $dir" start >/dev/null
createdb -h 127.0.0.1 -p "$pgport" -U sparky sparky_test

node "$here/mock-llm.mjs" >"$dir/mock.log" 2>&1 &
echo $! >"$dir/mock.pid"

openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj '/CN=Sparky test' \
  -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -addext 'extendedKeyUsage=serverAuth' \
  -addext 'basicConstraints=critical,CA:TRUE' \
  -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
SPARKY_TEST_PORT="$port" SPARKY_TEST_HTTPS_PORT="$https" \
  node "$here/https.mjs" "$dir" >"$dir/https.log" 2>&1 &
echo $! >"$dir/https.pid"

cd "$repo/SparkyFitnessServer"
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
  SPARKY_FITNESS_DB_HOST=127.0.0.1 SPARKY_FITNESS_DB_PORT="$pgport" \
  SPARKY_FITNESS_DB_NAME=sparky_test SPARKY_FITNESS_DB_USER=sparky \
  SPARKY_FITNESS_DB_PASSWORD=test SPARKY_FITNESS_APP_DB_USER=sparky_app \
  SPARKY_FITNESS_APP_DB_PASSWORD=test \
  SPARKY_FITNESS_API_ENCRYPTION_KEY="$(openssl rand -hex 32)" \
  BETTER_AUTH_SECRET="$(openssl rand -hex 32)" \
  SPARKY_FITNESS_FRONTEND_URL="$url" SPARKY_FITNESS_SERVER_PORT="$port" \
  SPARKY_FITNESS_LOG_LEVEL=WARN NODE_ENV=production \
  SPARKY_FITNESS_SIGN_IN_RATELIMIT_MAX=100 ALLOW_PRIVATE_NETWORK_AI=true \
  TZ=Europe/Copenhagen \
  node --import tsx index.ts >"$dir/server.log" 2>&1 &
echo $! >"$dir/server.pid"

for _ in $(seq 120); do
  curl -fs "http://127.0.0.1:$port/api/health/ready" >/dev/null && break
  kill -0 "$(cat "$dir/server.pid")" || { tail -40 "$dir/server.log"; exit 1; }
  sleep 1
done

call() {
  curl -fsS --noproxy localhost --cacert "$dir/cert.pem" \
    -b "$dir/jar" -c "$dir/jar" -H 'Content-Type: application/json' \
    -H "Origin: $url" "$@"
}

# Makes the user, answers for the link in the mail, and logs in.
login='{"email":"test@example.com","password":"Testpass123!","name":"Test"}'
call "$url/api/auth/sign-up/email" -d "$login" -o /dev/null
psql -q -h 127.0.0.1 -p "$pgport" -U sparky sparky_test \
  -c "UPDATE \"user\" SET email_verified = true"
call "$url/api/auth/sign-in/email" -d "$login" -o /dev/null
call "$url/api/chat" -o /dev/null -d "{\"action\":\"save_ai_service_settings\",\"service_data\":{\"service_name\":\"Mock\",\"service_type\":\"openai_compatible\",\"custom_url\":\"http://127.0.0.1:${MOCK_LLM_PORT:-4010}/v1\",\"api_key\":\"test\",\"model_name\":\"mock\",\"is_active\":true}}"
# A 24-hour clock, and none of the falling snow and stars of the season: while
# something moves all the time, the test tool waits minutes for a still screen.
call -X PUT "$url/api/user-preferences" -o /dev/null -d '{"time_format":"HH:mm"}'
call -X PATCH "$url/api/user-preferences/features" -o /dev/null \
  -d '{"mobile":{"seasonal":false}}'
echo "Ready: $url  (test@example.com / Testpass123!)  files: $dir"
