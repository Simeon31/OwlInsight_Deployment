#!/usr/bin/env bash
# Creates an account: ./add-user.sh <username>. Prints a one-time password that must be changed at first login.
set -euo pipefail
cd "$(dirname "$0")"
user="${1:?Usage: ./add-user.sh <username>}"
password="$(openssl rand -hex 8)"
docker compose exec -T -e NEW_USER="$user" -e NEW_PASSWORD="$password" keycloak bash -euc '
  kc() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm.config; }
  kc config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD"
  kc create users -r owlinsight-security -s username="$NEW_USER" -s enabled=true
  kc set-password -r owlinsight-security --username "$NEW_USER" --new-password "$NEW_PASSWORD" --temporary
  rm -f /tmp/kcadm.config'
echo "User: $user   One-time password: $password"
