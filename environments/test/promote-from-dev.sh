#!/usr/bin/env bash
# 把当前正在运行的 mini-dev 版本晋级到 mini-test。
#
# 读取 mini-dev 三个应用容器的 OCI revision（必须一致且健康），
# 用同一份 /data/mini_program/releases/<SHA> 为 test 域名重建
# mini-test-backend/admin/eap，再只切换三个应用容器。
# 不复制 mini-dev 前端镜像（NEXT_PUBLIC_* 已按 dev 域名烘焙）。
# 不启动、迁移或重启 mini-test MSSQL。
#
# 默认 dry-run：
#   ./promote-from-dev.sh
# 真正构建并切换应用：
#   ./promote-from-dev.sh --apply
# 更新数据库
#   ./test-compose.sh --profile database-init run --rm --no-deps migrate

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE="/data/mini_program"
TEST_ENV="${SCRIPT_DIR}/test.env"
DEV_ENV="${BASE}/environments/dev/dev.env"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
SERVICES=(backend admin eap)

apply=false
skip_build=false
skip_smoke=false

usage() {
  cat <<'EOF'
用法：
  ./promote-from-dev.sh [选项]

选项：
  --apply         更新 test.env、构建 mini-test 镜像并切换三个应用
  --skip-build    镜像已存在时跳过 docker compose build
  --skip-smoke    启动后跳过公网健康检查
  -h, --help      显示帮助

不操作：mini-test MSSQL、db-init、migrate、dev 环境、生产环境。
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
  actual="$(read_env "${key}" "${TEST_ENV}")"
  [[ "${actual}" == "${expected}" ]] \
    || die "test.env 固定项不匹配：${key}（期望 ${expected}）"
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

update_test_env_version() {
  local sha="$1"
  SHA="${sha}" ENV_FILE="${TEST_ENV}" python3 - <<'PY'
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
    "BACKEND_IMAGE": f"mini-test-backend:{sha}",
    "ADMIN_IMAGE": f"mini-test-admin:{sha}",
    "EAP_IMAGE": f"mini-test-eap:{sha}",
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
  chmod 600 "${TEST_ENV}"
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
[[ -f "${TEST_ENV}" ]] || die "缺少 ${TEST_ENV}"
[[ -f "${SCRIPT_DIR}/compose.test.yml" ]] || die "缺少 compose.test.yml"

backend_sha="$(container_revision mini-dev backend)"
admin_sha="$(container_revision mini-dev admin)"
eap_sha="$(container_revision mini-dev eap)"
[[ "${backend_sha}" == "${admin_sha}" && "${backend_sha}" == "${eap_sha}" ]] \
  || die "mini-dev 三个应用 revision 不一致：backend=${backend_sha} admin=${admin_sha} eap=${eap_sha}"
sha="${backend_sha}"

if [[ -f "${DEV_ENV}" ]]; then
  dev_env_sha="$(read_env APP_VERSION "${DEV_ENV}")"
  [[ "${dev_env_sha}" == "${sha}" ]] \
    || die "mini-dev 运行 SHA 与 environments/dev/dev.env APP_VERSION 不一致"
fi

release_dir="${BASE}/releases/${sha}"
[[ -f "${release_dir}/deploy/compose.yml" ]] \
  || die "dev 对应的 release 不存在：${release_dir}"

assert_env APP_ENV test
assert_env AUTO_MIGRATE_SCHEMA false
assert_env DB_NAME lxxlBuild_test
assert_env DB_USER mini_test_app
assert_env BASE_URL https://test.eap.ji-psy.com
assert_env ADMIN_PUBLIC_API_BASE_URL https://test.admin.ji-psy.com
assert_env EAP_PUBLIC_API_BASE_URL https://test.eap.ji-psy.com
assert_env EAP_PUBLIC_SITE_URL https://test.eap.ji-psy.com
assert_env CORS_ALLOWED_ORIGINS "https://test.eap.ji-psy.com,https://test.admin.ji-psy.com,https://test.corp.eap.ji-psy.com,https://corp.eap.ji-psy.com"
assert_env NEXT_PUBLIC_ZHONGJIAN_SITE_BASE_URL https://test.corp.eap.ji-psy.com/onboarding
assert_env UPLOAD_HOST_DIR /data/mini_program/shared/test/uploads

mssql_health="$(
  docker inspect --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
    mini-test-mssql-1 2>/dev/null || true
)"
[[ "${mssql_health}" == "healthy" ]] \
  || die "mini-test-mssql-1 必须 healthy，当前：${mssql_health:-missing}"

current_test_sha=""
if docker inspect mini-test-backend-1 >/dev/null 2>&1; then
  current_test_sha="$(
    docker inspect mini-test-backend-1 \
      --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      2>/dev/null || true
  )"
  [[ "${current_test_sha}" != "<no value>" ]] || current_test_sha=""
fi

info "源环境：mini-dev（当前运行 SHA ${sha}）"
info "目标环境：mini-test（当前 SHA ${current_test_sha:-unknown}）"
info "源码目录：${release_dir}"
info "目标镜像：mini-test-backend/admin/eap:${sha}"
info "数据库：保持 mini-test-mssql-1 / lxxlBuild_test 不变"

if [[ "${apply}" == false ]]; then
  info "DRY-RUN 完成；未修改 test.env、未构建、未切换容器"
  info "确认后执行：${SCRIPT_DIR}/promote-from-dev.sh --apply"
  exit 0
fi

if [[ "${current_test_sha}" == "${sha}" ]] \
  && docker image inspect "mini-test-backend:${sha}" >/dev/null 2>&1 \
  && docker image inspect "mini-test-admin:${sha}" >/dev/null 2>&1 \
  && docker image inspect "mini-test-eap:${sha}" >/dev/null 2>&1; then
  info "test 已运行同一 SHA 且本地镜像存在；仅重建应用容器"
  skip_build=true
fi

backup="${TEST_ENV}.bak.$(date -u '+%Y%m%dT%H%M%SZ')"
install -m 600 "${TEST_ENV}" "${backup}"
info "已备份 test.env -> ${backup}"
update_test_env_version "${sha}"
info "已将 test.env 版本更新为 ${sha}"

"${SCRIPT_DIR}/test-compose.sh" config --quiet

if [[ "${skip_build}" == false ]]; then
  info "按 test 域名构建 backend/admin/eap"
  "${SCRIPT_DIR}/test-compose.sh" build backend admin eap
else
  info "跳过构建，使用已有 mini-test-*:${sha}"
fi

for service in "${SERVICES[@]}"; do
  docker image inspect "mini-test-${service}:${sha}" >/dev/null \
    || die "缺少本地镜像 mini-test-${service}:${sha}"
done

info "切换 mini-test 三个应用；MSSQL 不在命令中"
"${SCRIPT_DIR}/test-compose.sh" up -d \
  --no-deps \
  --no-build \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  "${SERVICES[@]}"

for service in "${SERVICES[@]}"; do
  running="$(
    docker inspect --format '{{.Config.Image}}' "mini-test-${service}-1"
  )"
  [[ "${running}" == "mini-test-${service}:${sha}" ]] \
    || die "${service} 运行镜像不是 mini-test-${service}:${sha}，当前：${running}"
done

"${SCRIPT_DIR}/test-compose.sh" ps

if [[ "${skip_smoke}" == false ]]; then
  info "检查公网 test 健康接口"
  for url in \
    https://test.admin.ji-psy.com/health \
    https://test.eap.ji-psy.com/health \
    https://test.eap.ji-psy.com/healthz; do
    curl -fsS --connect-timeout 5 --max-time 15 "${url}" >/dev/null \
      || die "健康检查失败：${url}"
  done
  info "公网健康检查通过"
fi

info "已将 mini-dev ${sha} 晋级到 mini-test；数据库未改动"
