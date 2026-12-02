#!/usr/bin/env bash
# 首次创建 mini-production MSSQL 和 lxxlBuild_production。
# 不切换应用、不碰 mini-dev / mini-test、不碰独立 mssql-server。
#
# 默认 dry-run：
#   ./bootstrap-production-db.sh
# 真正执行：
#   ./bootstrap-production-db.sh --apply

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/production.env"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"

apply=false

usage() {
  cat <<'EOF'
用法：
  ./bootstrap-production-db.sh [--apply]

首次建库顺序：
  1. up -d --wait mssql
  2. database-init profile：db-init（建空库）
  3. migrate：ensure_schema.py
  4. migrate：量表三表 --apply --confirm-database lxxlBuild_production
  5. migrate：provision_runtime_db_user.py --apply

不操作：backend/admin/eap、dev、test、systemd 正式站。
EOF
}

info() { printf '[INFO] %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$1" >&2; exit "${2:-1}"; }

read_env() {
  awk -F= -v key="$1" '$1 == key { print $2; exit }' "${ENV_FILE}"
}

while (($#)); do
  case "$1" in
    --apply) apply=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1" 64 ;;
  esac
done

[[ -f "${ENV_FILE}" ]] || die "缺少 ${ENV_FILE}"
[[ "$(read_env APP_ENV)" == production ]] || die "APP_ENV 必须是 production"
[[ "$(read_env AUTO_MIGRATE_SCHEMA)" == false ]] || die "AUTO_MIGRATE_SCHEMA 必须是 false"
[[ "$(read_env DB_NAME)" == lxxlBuild_production ]] || die "DB_NAME 必须是 lxxlBuild_production"

sha="$(read_env APP_VERSION)"
[[ "${sha}" =~ ^[0-9a-f]{40}$ ]] || die "production.env APP_VERSION 不是完整 Git SHA"
[[ -f "/data/mini_program/releases/${sha}/deploy/compose.yml" ]] \
  || die "缺少 release：/data/mini_program/releases/${sha}"

info "将创建/确认独立库 lxxlBuild_production（容器 mini-production-mssql-1）"
info "使用镜像 mini-production-backend:${sha} 跑 db-init/migrate"
info "不触碰宿主机 1433 上的独立 mssql-server"

if [[ "${apply}" == false ]]; then
  info "DRY-RUN 完成；未启动 MSSQL、未改表"
  info "确认后执行：${SCRIPT_DIR}/bootstrap-production-db.sh --apply"
  exit 0
fi

if ! docker image inspect "mini-production-backend:${sha}" >/dev/null 2>&1; then
  info "缺少 backend 镜像，先按生产域名构建 backend"
  "${SCRIPT_DIR}/production-compose.sh" build backend
fi

info "启动 mini-production MSSQL"
"${SCRIPT_DIR}/production-compose.sh" up -d --wait --wait-timeout "${WAIT_TIMEOUT}" mssql

info "db-init：CREATE DATABASE 若尚不存在"
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps db-init

info "ensure_schema.py：通用业务表"
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps migrate

info "量表三表预检"
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --preflight

info "量表三表 apply"
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --apply --confirm-database lxxlBuild_production

info "创建运行账户 mini_production_app"
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps migrate \
  python provision_runtime_db_user.py
"${SCRIPT_DIR}/production-compose.sh" --profile database-init run --rm --no-deps migrate \
  python provision_runtime_db_user.py --apply --confirm-database lxxlBuild_production

"${SCRIPT_DIR}/production-compose.sh" ps
info "首次建库完成；尚未启动 backend/admin/eap"
info "下一步：./promote-from-test.sh --apply"
