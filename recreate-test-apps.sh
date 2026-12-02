#!/usr/bin/env bash

set -Eeuo pipefail

PROJECT="mini-test"
BACKEND_CONTAINER="${PROJECT}-backend-1"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"

[[ "${1:-}" == "--check" || $# -eq 0 ]] || {
  echo "用法：$0 [--check]" >&2
  exit 2
}
check_only=false
[[ "${1:-}" == "--check" ]] && check_only=true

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

[[ -f "${env_file}" ]] || {
  echo "环境文件不存在：${env_file}" >&2
  exit 1
}

env_version="$(
  awk -F= '$1 == "APP_VERSION" {print $2}' "${env_file}"
)"
image_tag="$(
  awk -F= '$1 == "IMAGE_TAG" {print $2}' "${env_file}"
)"

[[ "${env_version}" == "${revision}" && "${image_tag}" == "${revision}" ]] || {
  echo "环境文件版本与当前镜像不一致，拒绝无构建重建" >&2
  echo "环境文件 APP_VERSION=${env_version}" >&2
  echo "环境文件 IMAGE_TAG=${image_tag}" >&2
  echo "当前镜像 revision=${revision}" >&2
  exit 1
}

compose=(
  docker compose
  --project-name "${PROJECT}"
  --file "${deploy_dir}/compose.yml"
  --file "${deploy_dir}/compose.test.yml"
  --env-file "${env_file}"
)

echo "发布目录：${deploy_dir%/deploy}"
echo "环境文件：${env_file}"
echo "镜像版本：${revision}"

"${compose[@]}" config --quiet

if [[ "${check_only}" == true ]]; then
  echo "配置检查通过；未重新创建容器"
  exit 0
fi

"${compose[@]}" up -d \
  --no-deps \
  --no-build \
  --force-recreate \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  backend eap admin

"${compose[@]}" ps

echo "Backend、EAP、Admin 已使用当前 test.env 重新创建"
