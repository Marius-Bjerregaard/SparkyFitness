#!/usr/bin/env bash
# Empties the test user's conversation and prints a login token for the server
# start.sh started.
set -euo pipefail
url="http://127.0.0.1:${SPARKY_TEST_PORT:-3910}"

answer="$(curl -sS -H 'Content-Type: application/json' -H "Origin: $url" \
  -d '{"email":"test@example.com","password":"Testpass123!"}' \
  "$url/api/auth/sign-in/email")"
token="$(node -p 'JSON.parse(process.argv[1]).token ?? ""' "$answer")"
[ -n "$token" ] || { echo "No login: $answer" >&2; exit 1; }

curl -fsS -o /dev/null -H "Authorization: Bearer $token" \
  -H 'Content-Type: application/json' -d '{}' \
  "$url/api/chat/clear-all-history"
echo "$token"
