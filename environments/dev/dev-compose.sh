#!/usr/bin/env bash

# docker compose 包装器：读取 dev.env 的 APP_VERSION，
# 用 releases/<SHA>/deploy/compose.yml + 本目录 compose.dev.yml 操作 mini-dev。
# 后面参数原样传给 docker compose。
#
# 常见命令：
#   ./dev-compose.sh ps                                                      # 查看容器状态
#   ./dev-compose.sh logs --tail 100 backend                                 # 看 backend 最近 100 行日志
#   ./dev-compose.sh logs -f eap                                             # 跟踪 eap 日志
#   ./dev-compose.sh restart backend admin eap                               # 重启指定服务
#   ./dev-compose.sh stop backend admin eap                                  # 停止指定服务
#   ./dev-compose.sh exec backend bash                                       # 进入 backend 容器 shell
#   ./dev-compose.sh config --quiet                                          # 校验并渲染合并后的 compose 配置
#   ./dev-compose.sh build backend admin eap                                 # 构建指定服务镜像
#   ./dev-compose.sh up -d --no-deps --wait backend admin eap                # 启动并等待健康（可重建镜像）
#   ./dev-compose.sh up -d --no-deps --no-build --wait backend               # 启动 backend（不重建镜像）
#   ./dev-compose.sh up -d --no-deps --no-build --force-recreate --wait backend admin eap  # 强制重建容器（注入新环境变量时常用）
#   ./dev-compose.sh --profile database-init run --rm --no-deps migrate      # 跑数据库迁移（改表结构）
#   ./dev-compose.sh down                                                    # 停止并移除本环境容器（勿加 -v）
#
# 禁止 down -v，否则会删除独立 dev 数据库卷。日常发版不要带 mssql。
set -Eeuo pipefail

BASE="/data/mini_program"
DEV_ROOT="${BASE}/environments/dev"
ENV_FILE="${DEV_ROOT}/dev.env"

[[ -f "${ENV_FILE}" ]] || {
  echo "缺少 ${ENV_FILE}" >&2
  exit 1
}

SHA="$(awk -F= '$1 == "APP_VERSION" {print $2; exit}' "${ENV_FILE}")"
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || {
  echo "dev.env APP_VERSION 不是完整 Git SHA" >&2
  exit 1
}

RELEASE="${BASE}/releases/${SHA}"
[[ -f "${RELEASE}/deploy/compose.yml" ]] || {
  echo "缺少 release：${RELEASE}" >&2
  exit 1
}

exec docker compose \
  --project-name mini-dev \
  --file "${RELEASE}/deploy/compose.yml" \
  --file "${DEV_ROOT}/compose.dev.yml" \
  --env-file "${ENV_FILE}" \
  "$@"
