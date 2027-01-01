#!/usr/bin/env bash
# Starts a throwaway SparkyFitness server with a mock AI service and one test
# user, for trying the app. Needs PostgreSQL, Node and an installed workspace
# (pnpm install --filter "sparkyfitnessserver..."). Everything it makes lives in
# $SPARKY_TEST_DIR and is gone when that folder is deleted.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
dir="${SPARKY_TEST_DIR:-$(mktemp -d)}"
port="${SPARKY_TEST_PORT:-3910}"
pgport="${SPARKY_TEST_PGPORT:-55432}"
url="http://127.0.0.1:$port"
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

SPARKY_TEST_PORT="$port" node "$here/flaky.mjs" >"$dir/flaky.log" 2>&1 &
echo $! >"$dir/flaky.pid"

SPARKY_TEST_PORT="$port" node "$here/mock-access.mjs" >"$dir/access.log" 2>&1 &
echo $! >"$dir/access.pid"

# The sign-in provider has to use https, so it gets a certificate of its own.
login="${MOCK_LOGIN_PORT:-4020}"
mkdir "$dir/login"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj '/CN=Sparky test' \
  -addext 'subjectAltName=DNS:localhost' -addext 'extendedKeyUsage=serverAuth' \
  -addext 'basicConstraints=critical,CA:TRUE' \
  -keyout "$dir/login/key.pem" -out "$dir/login/cert.pem" 2>/dev/null
node "$here/mock-login.mjs" "$dir/login" >"$dir/mock-login.log" 2>&1 &
echo $! >"$dir/mock-login.pid"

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
  NODE_EXTRA_CA_CERTS="$dir/login/cert.pem" \
  SPARKY_FITNESS_OIDC_AUTH_ENABLED=true SPARKY_FITNESS_OIDC_PROVIDER_SLUG=prove-id \
  SPARKY_FITNESS_OIDC_PROVIDER_NAME=Prøve-ID \
  SPARKY_FITNESS_OIDC_ISSUER_URL="https://localhost:$((login + 1))" \
  SPARKY_FITNESS_OIDC_CLIENT_ID=sparky SPARKY_FITNESS_OIDC_CLIENT_SECRET=secret \
  SPARKY_FITNESS_EMAIL_HOST=127.0.0.1 SPARKY_FITNESS_EMAIL_PORT="$((login + 2))" \
  SPARKY_FITNESS_EMAIL_USER=test SPARKY_FITNESS_EMAIL_PASS=test \
  SPARKY_FITNESS_SIGN_IN_RATELIMIT_MAX=100 ALLOW_PRIVATE_NETWORK_AI=true TZ=Europe/Copenhagen \
  node --import tsx index.ts >"$dir/server.log" 2>&1 &
echo $! >"$dir/server.pid"

for _ in $(seq 120); do
  curl -fs "$url/api/health/ready" >/dev/null && break
  kill -0 "$(cat "$dir/server.pid")" || { tail -40 "$dir/server.log"; exit 1; }
  sleep 1
done

call() {
  curl -fsS -b "$dir/jar" -c "$dir/jar" -H 'Content-Type: application/json' \
    -H "Origin: $url" "$@"
}
# Makes a user, answers for the link in the mail, and logs in.
person() {
  rm -f "$dir/jar"
  local login="{\"email\":\"$1\",\"password\":\"Testpass123!\",\"name\":\"Test\"}"
  call "$url/api/auth/sign-up/email" -d "$login" -o /dev/null
  psql -q -h 127.0.0.1 -p "$pgport" -U sparky sparky_test \
    -c "UPDATE \"user\" SET email_verified = true WHERE email = '$1'"
  call "$url/api/auth/sign-in/email" -d "$login" -o /dev/null
}

# Logs in with a code from an app or a mail as well.
person two@example.com
secret="$(call "$url/api/auth/two-factor/enable" -d '{"password":"Testpass123!"}' |
  sed -E 's/.*secret=([A-Z2-7]+).*/\1/')"
echo "$secret" >"$dir/login/secret"
code="$(curl -fsS "http://127.0.0.1:$login/totp")"
call "$url/api/auth/two-factor/verify-totp" -d "{\"code\":\"$code\"}" -o /dev/null
call "$url/api/identity/mfa/email-toggle" -d '{"enabled":true}' -o /dev/null

person test@example.com
call "$url/api/chat" -o /dev/null -d "{\"action\":\"save_ai_service_settings\",\"service_data\":{\"service_name\":\"Mock\",\"service_type\":\"openai_compatible\",\"custom_url\":\"http://127.0.0.1:${MOCK_LLM_PORT:-4010}/v1\",\"api_key\":\"test\",\"model_name\":\"mock\",\"is_active\":true}}"
echo "Ready: $url  (test@example.com / Testpass123!)  files: $dir"
