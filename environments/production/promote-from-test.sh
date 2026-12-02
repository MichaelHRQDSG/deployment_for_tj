#!/usr/bin/env bash
# 把当前正在运行的 mini-test 版本晋级到 mini-production。
#
# 读取 mini-test 三个应用容器的 OCI revision（必须一致且健康），
# 用同一份 /data/mini_program/releases/<SHA> 为生产域名重建
# mini-production-backend/admin/eap，再只切换三个应用容器。
# 不复制 mini-test 前端镜像（NEXT_PUBLIC_* 已按 test 域名烘焙）。
# 不启动、迁移或重启 mini-production MSSQL。
#
# 默认 dry-run：
#   ./promote-from-test.sh
# 真正构建并切换应用：
#   ./promote-from-test.sh --apply

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE="/data/mini_program"
PROD_ENV="${SCRIPT_DIR}/production.env"
TEST_ENV="${BASE}/environments/test/test.env"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
SERVICES=(backend admin eap)

apply=false
skip_build=false
skip_smoke=false

usage() {
  cat <<'EOF'
用法：
  ./promote-from-test.sh [选项]

选项：
  --apply         更新 production.env、构建 mini-production 镜像并切换三个应用
  --skip-build    镜像已存在时跳过 docker compose build
  --skip-smoke    启动后跳过 loopback 健康检查
  -h, --help      显示帮助

不操作：mini-production MSSQL、db-init、migrate、dev、test、现有 systemd 正式站。
EOF
}

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$1" >&2; exit "${2:-1}"; }

read_env() {
  local key="$1"
  local file="$2"
  awk -F= -v key="${key}" '$1 == key { print $2; exit }' "${file}"
}

assert_env() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(read_env "${key}" "${PROD_ENV}")"
  [[ "${actual}" == "${expected}" ]] \
    || die "production.env 固定项不匹配：${key}（期望 ${expected}）"
}

container_revision() {
  local project="$1"
  local service="$2"
  local container="${project}-${service}-1"
  local health revision

  health="$(
    docker inspect --format \
      '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
      "${container}" 2>/dev/null || true
  )"
  [[ "${health}" == "healthy" ]] \
    || die "${container} 必须存在且 healthy，当前：${health:-missing}"
  revision="$(
    docker inspect --format \
      '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      "${container}"
  )"
  [[ "${revision}" != "<no value>" ]] || revision=""
  [[ "${revision}" =~ ^[0-9a-f]{40}$ ]] \
    || die "无法读取 ${container} 的完整 Git SHA revision"
  printf '%s\n' "${revision}"
}

update_prod_env_version() {
  local sha="$1"
  SHA="${sha}" ENV_FILE="${PROD_ENV}" python3 - <<'PY'
import os
from pathlib import Path

path = Path(os.environ["ENV_FILE"])
sha = os.environ["SHA"]
text = path.read_text(encoding="utf-8")
lines = text.splitlines(keepends=True)
values = {
    "APP_VERSION": sha,
    "VCS_REF": sha,
    "IMAGE_TAG": sha,
    "BACKEND_IMAGE": f"mini-production-backend:{sha}",
    "ADMIN_IMAGE": f"mini-production-admin:{sha}",
    "EAP_IMAGE": f"mini-production-eap:{sha}",
}
seen = {key: 0 for key in values}
out = []
for line in lines:
    key = line.split("=", 1)[0] if "=" in line and not line.lstrip().startswith("#") else ""
    if key in values:
        seen[key] += 1
        if seen[key] != 1:
            raise SystemExit(f"{key} duplicated in {path}")
        newline = "\n" if line.endswith("\n") else ""
        out.append(f"{key}={values[key]}{newline}")
    else:
        out.append(line)
missing = [key for key, count in seen.items() if count == 0]
if missing:
    if out and not out[-1].endswith("\n"):
        out.append("\n")
    for key in missing:
        out.append(f"{key}={values[key]}\n")
path.write_text("".join(out), encoding="utf-8")
PY
  chmod 600 "${PROD_ENV}"
}

while (($#)); do
  case "$1" in
    --apply) apply=true; shift ;;
    --skip-build) skip_build=true; shift ;;
    --skip-smoke) skip_smoke=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1" 64 ;;
  esac
done

[[ "${skip_build}" == false || "${apply}" == true ]] \
  || die "--skip-build 必须与 --apply 一起使用"
[[ "${skip_smoke}" == false || "${apply}" == true ]] \
  || die "--skip-smoke 必须与 --apply 一起使用"

command -v docker >/dev/null 2>&1 || die "未找到 docker"
command -v python3 >/dev/null 2>&1 || die "未找到 python3"
[[ -f "${PROD_ENV}" ]] || die "缺少 ${PROD_ENV}"
[[ -f "${SCRIPT_DIR}/compose.production.yml" ]] || die "缺少 compose.production.yml"

backend_sha="$(container_revision mini-test backend)"
admin_sha="$(container_revision mini-test admin)"
eap_sha="$(container_revision mini-test eap)"
[[ "${backend_sha}" == "${admin_sha}" && "${backend_sha}" == "${eap_sha}" ]] \
  || die "mini-test 三个应用 revision 不一致：backend=${backend_sha} admin=${admin_sha} eap=${eap_sha}"
sha="${backend_sha}"

if [[ -f "${TEST_ENV}" ]]; then
  test_env_sha="$(read_env APP_VERSION "${TEST_ENV}")"
  [[ "${test_env_sha}" == "${sha}" ]] \
    || die "mini-test 运行 SHA 与 environments/test/test.env APP_VERSION 不一致"
fi

release_dir="${BASE}/releases/${sha}"
[[ -f "${release_dir}/deploy/compose.yml" ]] \
  || die "test 对应的 release 不存在：${release_dir}"

assert_env APP_ENV production
assert_env AUTO_MIGRATE_SCHEMA false
assert_env ALLOW_SIMULATED_PAYMENT false
assert_env DB_NAME lxxlBuild_production
assert_env DB_USER mini_production_app
assert_env BASE_URL https://eap.ji-psy.com
assert_env ADMIN_PUBLIC_API_BASE_URL https://admin.ji-psy.com
assert_env EAP_PUBLIC_API_BASE_URL https://eap.ji-psy.com
assert_env EAP_PUBLIC_SITE_URL https://eap.ji-psy.com
assert_env CORS_ALLOWED_ORIGINS "https://eap.ji-psy.com,https://admin.ji-psy.com,https://corp.eap.ji-psy.com"
assert_env NEXT_PUBLIC_ZHONGJIAN_SITE_BASE_URL https://corp.eap.ji-psy.com/onboarding
assert_env UPLOAD_HOST_DIR /data/mini_program/shared/production/uploads

mssql_health="$(
  docker inspect --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
    mini-production-mssql-1 2>/dev/null || true
)"
if [[ "${apply}" == true ]]; then
  [[ "${mssql_health}" == "healthy" ]] \
    || die "mini-production-mssql-1 必须 healthy，当前：${mssql_health:-missing}。请先按 README 做首次建库。"
elif [[ "${mssql_health}" != "healthy" ]]; then
  warn "mini-production-mssql-1 当前：${mssql_health:-missing}；--apply 前必须先 ./bootstrap-production-db.sh --apply"
fi

current_prod_sha=""
if docker inspect mini-production-backend-1 >/dev/null 2>&1; then
  current_prod_sha="$(
    docker inspect mini-production-backend-1 \
      --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      2>/dev/null || true
  )"
  [[ "${current_prod_sha}" != "<no value>" ]] || current_prod_sha=""
fi

info "源环境：mini-test（当前运行 SHA ${sha}）"
info "目标环境：mini-production（当前 SHA ${current_prod_sha:-unknown}）"
info "源码目录：${release_dir}"
info "目标镜像：mini-production-backend/admin/eap:${sha}"
info "数据库：保持 mini-production-mssql-1 / lxxlBuild_production 不变"
info "正式域名 Nginx：不切换；当前 eap.ji-psy.com 仍指向 systemd"

if [[ "${apply}" == false ]]; then
  info "DRY-RUN 完成；未修改 production.env、未构建、未切换容器"
  info "确认后执行：${SCRIPT_DIR}/promote-from-test.sh --apply"
  exit 0
fi

if [[ "${current_prod_sha}" == "${sha}" ]] \
  && docker image inspect "mini-production-backend:${sha}" >/dev/null 2>&1 \
  && docker image inspect "mini-production-admin:${sha}" >/dev/null 2>&1 \
  && docker image inspect "mini-production-eap:${sha}" >/dev/null 2>&1; then
  info "production 已运行同一 SHA 且本地镜像存在；仅重建应用容器"
  skip_build=true
fi

backup="${PROD_ENV}.bak.$(date -u '+%Y%m%dT%H%M%SZ')"
install -m 600 "${PROD_ENV}" "${backup}"
info "已备份 production.env -> ${backup}"
update_prod_env_version "${sha}"
info "已将 production.env 版本更新为 ${sha}"

"${SCRIPT_DIR}/production-compose.sh" config --quiet

if [[ "${skip_build}" == false ]]; then
  info "按生产域名构建 backend/admin/eap"
  "${SCRIPT_DIR}/production-compose.sh" build backend admin eap
else
  info "跳过构建，使用已有 mini-production-*:${sha}"
fi

for service in "${SERVICES[@]}"; do
  docker image inspect "mini-production-${service}:${sha}" >/dev/null \
    || die "缺少本地镜像 mini-production-${service}:${sha}"
done

info "切换 mini-production 三个应用；MSSQL 不在命令中"
"${SCRIPT_DIR}/production-compose.sh" up -d \
  --no-deps \
  --no-build \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  "${SERVICES[@]}"

for service in "${SERVICES[@]}"; do
  running="$(
    docker inspect --format '{{.Config.Image}}' "mini-production-${service}-1"
  )"
  [[ "${running}" == "mini-production-${service}:${sha}" ]] \
    || die "${service} 运行镜像不是 mini-production-${service}:${sha}，当前：${running}"
done

"${SCRIPT_DIR}/production-compose.sh" ps

if [[ "${skip_smoke}" == false ]]; then
  info "检查 Docker production loopback 健康接口（不走正式域名）"
  for url in \
    http://127.0.0.1:23001/health \
    http://127.0.0.1:23000/health \
    http://127.0.0.1:28000/health/ready; do
    curl -fsS --connect-timeout 5 --max-time 15 "${url}" >/dev/null \
      || die "健康检查失败：${url}"
  done
  info "loopback 健康检查通过"
fi

info "已将 mini-test ${sha} 晋级到 mini-production；数据库未改动；正式域名未切换"
