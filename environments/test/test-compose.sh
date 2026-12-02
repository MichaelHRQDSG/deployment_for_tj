#!/usr/bin/env bash
#
# docker compose 包装器：读取 test.env 的 APP_VERSION，
# 用 releases/<SHA>/deploy/compose.yml + 本目录 compose.test.yml 操作 mini-test。
# 后面参数原样传给 docker compose。
#
# 常见命令：
#   ./test-compose.sh ps
#   ./test-compose.sh logs --tail 100 backend
#   ./test-compose.sh logs -f eap
#   ./test-compose.sh restart backend admin eap
#   ./test-compose.sh stop backend admin eap
#   ./test-compose.sh exec backend bash
#   ./test-compose.sh config --quiet
#   ./test-compose.sh --no-cache build backend admin eap
#   ./test-compose.sh up -d --no-deps --wait backend admin eap
#   ./test-compose.sh up -d --no-deps --no-build --wait backend
#   ./test-compose.sh up -d --no-deps --no-build --force-recreate --wait backend admin eap
#   ./test-compose.sh --profile database-init run --rm --no-deps migrate
#   ./test-compose.sh down
#
# 禁止 down -v，否则会删除独立 test 数据库卷。日常发版不要带 mssql。
set -Eeuo pipefail

BASE="/data/mini_program"
TEST_ROOT="${BASE}/environments/test"
ENV_FILE="${TEST_ROOT}/test.env"

[[ -f "${ENV_FILE}" ]] || {
  echo "缺少 ${ENV_FILE}" >&2
  exit 1
}

SHA="$(awk -F= '$1 == "APP_VERSION" {print $2; exit}' "${ENV_FILE}")"
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || {
  echo "test.env APP_VERSION 不是完整 Git SHA" >&2
  exit 1
}

RELEASE="${BASE}/releases/${SHA}"
[[ -f "${RELEASE}/deploy/compose.yml" ]] || {
  echo "缺少 release：${RELEASE}" >&2
  exit 1
}

exec docker compose \
  --project-name mini-test \
  --file "${RELEASE}/deploy/compose.yml" \
  --file "${TEST_ROOT}/compose.test.yml" \
  --env-file "${ENV_FILE}" \
  "$@"
