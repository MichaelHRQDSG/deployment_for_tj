#!/usr/bin/env bash
# 将 mini-test（Docker 测试环境）应用容器回退到指定 Git SHA 镜像。
# 默认目标：24a95af56676b08bb8430709f5e8014f5aa2f8b6
#
# 只回滚 backend / eap / admin，不动 mssql 容器与数据卷，不操作 systemd 旧环境。
#
# 用法：
#   ./rollback-test-to-24a95af.sh              # dry-run，只检查不执行
#   ./rollback-test-to-24a95af.sh --apply      # 真正回退
#   ./rollback-test-to-24a95af.sh --apply --skip-smoke
#   TARGET_SHA=其他完整SHA ./rollback-test-to-24a95af.sh --apply

set -Eeuo pipefail

PROJECT="mini-test"
RELEASES_ROOT="/data/mini_program/releases"
DEFAULT_TARGET="24a95af56676b08bb8430709f5e8014f5aa2f8b6"
TARGET_SHA="${TARGET_SHA:-${DEFAULT_TARGET}}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
PUBLIC_IP="${PUBLIC_IP:-124.221.56.121}"

apply=false
skip_smoke=false

usage() {
  cat <<EOF
用法：
  $0 [--apply] [--skip-smoke] [--target SHA]

选项：
  --apply         真正执行回退；不加则只做 dry-run
  --skip-smoke    回退后跳过公网冒烟测试
  --target SHA    回退目标完整 40 位 Git SHA（默认 ${DEFAULT_TARGET}）
  -h, --help      显示帮助

环境变量：
  TARGET_SHA      同 --target
  WAIT_TIMEOUT    等待健康检查秒数，默认 180
  PUBLIC_IP       冒烟测试公网 IP，默认 124.221.56.121
EOF
}

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

while (($#)); do
  case "$1" in
    --apply)
      apply=true
      shift
      ;;
    --skip-smoke)
      skip_smoke=true
      shift
      ;;
    --target)
      [[ $# -ge 2 ]] || die "--target 缺少值"
      TARGET_SHA="$2"
      shift 2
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

[[ "${TARGET_SHA}" =~ ^[0-9a-f]{40}$ ]] \
  || die "目标必须是完整 40 位小写 Git SHA：${TARGET_SHA}"

command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker info >/dev/null 2>&1 || die "无法访问 Docker daemon"

release_dir="${RELEASES_ROOT}/${TARGET_SHA}"
deploy_dir="${release_dir}/deploy"
env_file="${deploy_dir}/env/test.env"
compose_file="${deploy_dir}/compose.yml"
override_file="${deploy_dir}/compose.test.yml"
smoke_script="${deploy_dir}/scripts/smoke.sh"

[[ -d "${release_dir}" ]] || die "本机没有该 release 目录：${release_dir}"
[[ -f "${compose_file}" ]] || die "缺少 ${compose_file}"
[[ -f "${override_file}" ]] || die "缺少 ${override_file}"
[[ -f "${env_file}" ]] || die "缺少环境文件：${env_file}"

env_app_version="$(awk -F= '$1 == "APP_VERSION" {print $2; exit}' "${env_file}")"
env_image_tag="$(awk -F= '$1 == "IMAGE_TAG" {print $2; exit}' "${env_file}")"
env_vcs_ref="$(awk -F= '$1 == "VCS_REF" {print $2; exit}' "${env_file}")"

[[ "${env_app_version}" == "${TARGET_SHA}" \
  && "${env_image_tag}" == "${TARGET_SHA}" \
  && "${env_vcs_ref}" == "${TARGET_SHA}" ]] \
  || die "release 内 test.env 版本字段与目标不一致：APP_VERSION=${env_app_version} IMAGE_TAG=${env_image_tag} VCS_REF=${env_vcs_ref}"

image_refs=(
  "mini-test-backend:${TARGET_SHA}"
  "mini-test-admin:${TARGET_SHA}"
  "mini-test-eap:${TARGET_SHA}"
)

for image_ref in "${image_refs[@]}"; do
  docker image inspect "${image_ref}" >/dev/null 2>&1 \
    || die "本机缺少回退镜像：${image_ref}"
done

database_health="$(
  docker inspect "${PROJECT}-mssql-1" \
    --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
    2>/dev/null || true
)"
[[ "${database_health}" == "healthy" ]] \
  || die "数据库容器 ${PROJECT}-mssql-1 未 healthy（当前：${database_health:-not found}）；拒绝回退应用"

compose=(
  docker compose
  --project-name "${PROJECT}"
  --file "${compose_file}"
  --file "${override_file}"
  --env-file "${env_file}"
)

current_backend_rev="$(
  docker inspect "${PROJECT}-backend-1" \
    --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
    2>/dev/null || true
)"
[[ "${current_backend_rev}" != "<no value>" ]] || current_backend_rev=""

info "项目：${PROJECT}"
info "目标版本：${TARGET_SHA}"
info "当前 backend revision：${current_backend_rev:-unknown}"
info "发布目录：${release_dir}"
info "环境文件：${env_file}"
info "将使用镜像："
for image_ref in "${image_refs[@]}"; do
  image_id="$(docker image inspect --format '{{.Id}}' "${image_ref}")"
  info "  ${image_ref} -> ${image_id}"
done
info "数据库：${PROJECT}-mssql-1 (${database_health}) — 不会重建或删卷"
warn "只回滚 backend/admin/eap；不回滚数据库 schema / uploads / assessment 数据"
warn "不操作 systemd 的 mini-test-backend / mini-test-eap / mini-test-admin"

"${compose[@]}" config --quiet
info "Compose 配置校验通过"

if [[ "${apply}" == false ]]; then
  info "DRY-RUN：未改动任何容器"
  info "将执行："
  printf '  %q ' "${compose[@]}"
  printf 'up -d --no-deps --no-build --force-recreate --wait --wait-timeout %q backend eap admin\n' \
    "${WAIT_TIMEOUT}"
  if [[ "${skip_smoke}" == false ]]; then
    info "之后将运行：${smoke_script} --environment test --expected-version ${TARGET_SHA} --public-ip ${PUBLIC_IP} --run"
  else
    info "之后将跳过冒烟测试"
  fi
  info "确认无误后加上 --apply 再执行"
  exit 0
fi

info "开始回退应用容器到 ${TARGET_SHA}"
"${compose[@]}" up -d \
  --no-deps \
  --no-build \
  --force-recreate \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  backend eap admin

info "回退后容器状态："
"${compose[@]}" ps

new_backend_rev="$(
  docker inspect "${PROJECT}-backend-1" \
    --format '{{index .Config.Labels "org.opencontainers.image.revision"}}'
)"
[[ "${new_backend_rev}" == "${TARGET_SHA}" ]] \
  || die "回退后 backend revision=${new_backend_rev}，期望 ${TARGET_SHA}"

if [[ "${skip_smoke}" == false ]]; then
  [[ -x "${smoke_script}" ]] || die "冒烟脚本不存在或不可执行：${smoke_script}"
  info "执行 test 公网冒烟测试"
  "${smoke_script}" \
    --environment test \
    --expected-version "${TARGET_SHA}" \
    --public-ip "${PUBLIC_IP}" \
    --run
else
  info "已跳过公网冒烟测试"
fi

info "回退完成：${PROJECT} 应用已运行 ${TARGET_SHA}"
info "访问：https://test.eap.ji-psy.com  https://test.admin.ji-psy.com"
