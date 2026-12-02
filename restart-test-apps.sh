#!/usr/bin/env bash

set -Eeuo pipefail

PROJECT_NAME="mini-test"
BACKEND_CONTAINER="${PROJECT_NAME}-backend-1"
DATABASE_CONTAINER="${PROJECT_NAME}-mssql-1"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
PUBLIC_IP="${PUBLIC_IP:-124.221.56.121}"

check_only=false
skip_smoke=false

usage() {
  cat <<'EOF'
用法：
  ./restart-test-apps.sh [--check] [--skip-smoke]

选项：
  --check       只检查当前配置和容器状态，不执行重启
  --skip-smoke  重启后不执行公网冒烟测试
  -h, --help    显示帮助

环境变量：
  WAIT_TIMEOUT  等待容器健康的秒数，默认 180
  PUBLIC_IP     冒烟测试使用的公网 IP，默认 124.221.56.121
EOF
}

info() {
  printf '[INFO] %s\n' "$*"
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

while (($#)); do
  case "$1" in
    --check)
      check_only=true
      shift
      ;;
    --skip-smoke)
      skip_smoke=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "未知参数：$1"
      ;;
  esac
done

command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker info >/dev/null 2>&1 || die "无法访问 Docker daemon"

docker inspect "${BACKEND_CONTAINER}" >/dev/null 2>&1 \
  || die "未找到 ${BACKEND_CONTAINER}，无法确定当前 test 发布目录"

deploy_dir="$(
  docker inspect "${BACKEND_CONTAINER}" \
    --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}'
)"
env_file="$(
  docker inspect "${BACKEND_CONTAINER}" \
    --format '{{index .Config.Labels "com.docker.compose.project.environment_file"}}'
)"
revision="$(
  docker inspect "${BACKEND_CONTAINER}" \
    --format '{{index .Config.Labels "org.opencontainers.image.revision"}}'
)"

[[ "${deploy_dir}" == /data/mini_program/releases/*/deploy ]] \
  || die "Compose 工作目录不在预期 releases 路径：${deploy_dir}"
[[ -f "${deploy_dir}/compose.yml" ]] || die "缺少 ${deploy_dir}/compose.yml"
[[ -f "${deploy_dir}/compose.test.yml" ]] || die "缺少 ${deploy_dir}/compose.test.yml"
[[ -f "${env_file}" ]] || die "缺少环境文件：${env_file}"
[[ "${revision}" =~ ^[0-9a-f]{40}$ ]] || die "镜像 revision 不是完整 Git SHA"

compose=(
  docker compose
  --project-name "${PROJECT_NAME}"
  --file "${deploy_dir}/compose.yml"
  --file "${deploy_dir}/compose.test.yml"
  --env-file "${env_file}"
)

info "发布目录：${deploy_dir%/deploy}"
info "环境文件：${env_file}"
info "运行版本：${revision}"

"${compose[@]}" config --quiet

database_health="$(
  docker inspect "${DATABASE_CONTAINER}" \
    --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
    2>/dev/null || true
)"
[[ "${database_health}" == "healthy" ]] \
  || die "数据库容器未处于 healthy，取消应用重启：${database_health:-not found}"

info "当前容器状态："
"${compose[@]}" ps

if [[ "${check_only}" == true ]]; then
  info "检查通过；--check 模式未执行重启"
  exit 0
fi

info "重启 Backend"
"${compose[@]}" restart backend
"${compose[@]}" up -d \
  --no-deps \
  --no-build \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  backend

info "重启 EAP 和 Admin"
"${compose[@]}" restart eap admin
"${compose[@]}" up -d \
  --no-deps \
  --no-build \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  eap admin

info "重启后容器状态："
"${compose[@]}" ps

if [[ "${skip_smoke}" == false ]]; then
  smoke_script="${deploy_dir}/scripts/smoke.sh"
  [[ -x "${smoke_script}" ]] || die "冒烟脚本不存在或不可执行：${smoke_script}"

  info "执行 test 公网冒烟测试"
  "${smoke_script}" \
    --environment test \
    --expected-version "${revision}" \
    --public-ip "${PUBLIC_IP}" \
    --run
else
  info "已跳过公网冒烟测试"
fi

info "mini-test Backend、EAP、Admin 重启完成"
