#!/usr/bin/env bash
#
# docker compose 包装器：读取 production.env 的 APP_VERSION，
# 用 releases/<SHA>/deploy/compose.yml + 本目录 compose.production.yml 操作 mini-production。
# 后面参数原样传给 docker compose。
#
# 常见命令：
#   ./production-compose.sh ps
#   ./production-compose.sh logs --tail 100 backend
#   ./production-compose.sh logs -f eap
#   ./production-compose.sh restart backend admin eap
#   ./production-compose.sh stop backend admin eap
#   ./production-compose.sh exec backend bash
#   ./production-compose.sh config --quiet
#   ./production-compose.sh build --no-cache backend admin eap
#   ./production-compose.sh up -d --no-deps --wait backend admin eap
#   ./production-compose.sh up -d --no-deps --no-build --wait backend
#   ./production-compose.sh up -d --no-deps --no-build --force-recreate --wait backend admin eap
#   ./production-compose.sh --profile database-init run --rm --no-deps migrate
#   ./production-compose.sh down
#
# 禁止 down -v，否则会删除独立生产数据库卷。日常发版不要带 mssql。
set -Eeuo pipefail

BASE="/data/mini_program"
PROD_ROOT="${BASE}/environments/production"
ENV_FILE="${PROD_ROOT}/production.env"

[[ -f "${ENV_FILE}" ]] || {
  echo "缺少 ${ENV_FILE}" >&2
  exit 1
}

SHA="$(awk -F= '$1 == "APP_VERSION" {print $2; exit}' "${ENV_FILE}")"
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || {
  echo "production.env APP_VERSION 不是完整 Git SHA" >&2
  exit 1
}

RELEASE="${BASE}/releases/${SHA}"
[[ -f "${RELEASE}/deploy/compose.yml" ]] || {
  echo "缺少 release：${RELEASE}" >&2
  exit 1
}

exec docker compose \
  --project-name mini-production \
  --file "${RELEASE}/deploy/compose.yml" \
  --file "${PROD_ROOT}/compose.production.yml" \
  --env-file "${ENV_FILE}" \
  "$@"
