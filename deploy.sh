#!/usr/bin/env bash
# Runs releases on the server. GitHub Actions calls it through the owlinsight-deploy command; it can also be run by hand.
#   ./deploy.sh <web|gateway|english|java> <commit>   run the image CI published for that commit
#   ./deploy.sh config <commit>                       update this repository's files (compose, Caddy, realm) and apply them
#   ./deploy.sh rollback <service>                    go back to the version before the current one
#   ./deploy.sh status                                versions running now, and the last releases
#   ./deploy.sh ingest                                index the grammar book and the Java documentation
# A release that does not become healthy is rolled back by itself; the script then exits with an error.
set -euo pipefail

# Everything runs from main, so the file can be replaced by "config" while it runs
main() {
  cd "$(dirname "$0")"
  [ -f .env ] || fail "Copy .env.example to .env and fill it in first."
  host="$(setting SITE_HOST)"

  case "${1:-}" in
    web|gateway|english|java) locked release_service "$1" "${2:-}" ;;
    config) locked release_config "${2:-}" ;;
    rollback) locked rollback "${2:-}" ;;
    status) status ;;
    ingest) ingest ;;
    *) sed -n '2,8p' "$0"; exit 2 ;;
  esac
}

fail() { echo "ERROR: $*" >&2; exit 1; }

setting() { sed -n "s/^$1=//p" .env | tail -1; }

save_setting() { # name, value
  if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$2|" .env; else echo "$1=$2" >> .env; fi
}

tag_name() { echo "$(echo "$1" | tr '[:lower:]' '[:upper:]')_TAG"; }

check_commit() {
  [[ "$1" =~ ^[0-9a-f]{40}$ ]] || fail "Give the full 40-character commit, got '$1'."
}

# One release at a time, also when several repositories release together
locked() {
  exec 9> /tmp/owlinsight-deploy.lock
  flock --timeout 1800 9 || fail "Another release has been running for 30 minutes."
  "$@"
}

history() { # service, from, to, result
  printf '%s %-8s %-12s -> %-12s %s\n' "$(date -u +%FT%TZ)" "$1" "${2:0:12}" "${3:0:12}" "$4" >> releases.log
}

check() { # path, expected status
  local status=""
  for _ in $(seq 40); do
    # --resolve: works on the server even when its public address cannot be reached from inside
    status="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "$host:443:127.0.0.1" "https://$host$1" || true)"
    [ "$status" = "$2" ] && { echo "ok      $1"; return 0; }
    sleep 3
  done
  echo "FAILED  $1: got $status, expected $2"
  return 1
}

site_works() {
  check / 200 && check /realms/owlinsight-security/.well-known/openid-configuration 200 &&
    check /api/analyses 401 # the gateway is up and asks for a login
}

# Starts the service with the tag in .env and waits until its health check passes
start() { # service
  docker compose up --detach --no-deps --wait --wait-timeout 300 "$1"
}

release_service() { # service, commit
  local service="$1" commit="$2" name previous
  check_commit "$commit"
  name="$(tag_name "$service")"
  previous="$(setting "$name")"; previous="${previous:-main}"
  [ "$previous" = "$commit" ] && { echo "$service already runs $commit"; return 0; }

  save_setting "$name" "$commit"
  if ! docker compose pull --quiet "$service"; then
    save_setting "$name" "$previous"
    history "$service" "$previous" "$commit" pull-failed
    fail "Could not download the image for $commit. Did its CI run publish it, and is the package public?"
  fi

  echo "Starting $service at $commit"
  if start "$service" && site_works; then
    history "$service" "$previous" "$commit" ok
    save_setting "${name}_PREVIOUS" "$previous"
    docker image prune --all --force --filter until=72h > /dev/null
    echo "Released $service $commit"
    return 0
  fi

  echo "The new version is not healthy; going back to $previous"
  docker compose logs --no-color --tail 50 "$service" || true
  save_setting "$name" "$previous"
  start "$service" || true
  history "$service" "$previous" "$commit" rolled-back
  fail "$service $commit was rolled back to $previous"
}

rollback() { # service
  local service="$1" previous
  case "$service" in web|gateway|english|java) ;; *) fail "Name the service: web, gateway, english or java." ;; esac
  previous="$(setting "$(tag_name "$service")_PREVIOUS")"
  [ -n "$previous" ] && [ "$previous" != main ] || fail "No earlier version of $service is recorded."
  release_service "$service" "$previous"
}

release_config() { # commit
  local commit="$1" previous
  check_commit "$commit"
  previous="$(git rev-parse HEAD)"
  git fetch --quiet origin main
  git merge-base --is-ancestor "$commit" origin/main || fail "$commit is not on main."
  git checkout --quiet --detach "$commit"

  echo "Applying the configuration at $commit"
  # The Caddyfile is mounted, so a changed one is loaded without restarting Caddy
  if docker compose up --detach --remove-orphans --wait --wait-timeout 300 && reload_caddy && site_works; then
    history config "$previous" "$commit" ok
    return 0
  fi

  echo "The new configuration is not healthy; going back to $previous"
  git checkout --quiet --detach "$previous"
  docker compose up --detach --remove-orphans --wait --wait-timeout 300 && reload_caddy || true
  history config "$previous" "$commit" rolled-back
  fail "The configuration $commit was rolled back to $previous"
}

reload_caddy() {
  docker compose exec -T web caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
}

status() {
  echo "configuration: $(git log -1 --format='%h %s')"
  for service in web gateway english java; do
    printf '%-14s %s\n' "$service:" "$(setting "$(tag_name "$service")")"
  done
  echo
  docker compose ps --format 'table {{.Service}}\t{{.Status}}'
  echo
  if [ -f releases.log ]; then tail -10 releases.log; fi
}

ingest() {
  for service in english java; do
    docker compose run --rm -e RAG_INGEST_ON_STARTUP=true -e RAG_EXIT_AFTER_INGESTION=true "$service"
  done
}

main "$@"; exit
