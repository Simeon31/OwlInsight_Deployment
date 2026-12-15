#!/usr/bin/env bash
# Updates the server: ./deploy.sh [branch]   (default: main)
#   ./deploy.sh ingest   index the grammar book and the Java documentation (first time, or after changing them)
set -euo pipefail
cd "$(dirname "$0")"
[ -f .env ] || { echo "Copy .env.example to .env and fill it in first."; exit 1; }
setting() { sed -n "s/^$1=//p" .env | tail -1; }

if [ "${1:-}" = ingest ]; then
  for service in english java; do
    docker compose run --rm -e RAG_INGEST_ON_STARTUP=true -e RAG_EXIT_AFTER_INGESTION=true "$service"
  done
  exit
fi

branch="${1:-main}"
repos="$(setting REPOS_DIR)"; repos="${repos:-..}"
for repo in OwlInsight_Client OwlInsight_API_Gateway OwlInsight_English_Language_Service OwlInsight_Java_Language_Service; do
  git -C "$repos/$repo" fetch --quiet origin "$branch"
  git -C "$repos/$repo" checkout --quiet --detach FETCH_HEAD
  echo "$repo: $(git -C "$repos/$repo" log -1 --format='%h %s')"
done

# One at a time: building all images together needs more memory than the server has
for service in web gateway english java; do docker compose build --pull "$service"; done
docker image prune --force > /dev/null
docker compose up -d --remove-orphans

host="$(setting SITE_HOST)"
check() { # path, expected status
  for _ in $(seq 60); do
    # --resolve: works on the server even when its public address cannot be reached from inside
    status="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "$host:443:127.0.0.1" "https://$host$1" || true)"
    [ "$status" = "$2" ] && { echo "ok      $1"; return; }
    sleep 3
  done
  echo "FAILED  $1: got $status, expected $2. See: docker compose logs"; exit 1
}
check / 200
check /realms/owlinsight-security/.well-known/openid-configuration 200
check /api/analyses 401       # the gateway is up and asks for a login
echo "Deployed: https://$host"
docker compose ps --format 'table {{.Service}}\t{{.Status}}'
