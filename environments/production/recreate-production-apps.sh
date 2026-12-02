#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="mini-production"
ENV_FILE="${SCRIPT_DIR}/production.env"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
SERVICES=(backend eap admin)

[[ "${1:-}" == "--check" || $# -eq 0 ]] || {
  echo "用法：$0 [--check]" >&2
  exit 2
}

check_only=false
[[ "${1:-}" == "--check" ]] && check_only=true

[[ -f "${ENV_FILE}" ]] || {
  echo "环境文件不存在：${ENV_FILE}" >&2
  exit 1
}

env_version="$(
  awk -F= '$1 == "APP_VERSION" {print $2; exit}' "${ENV_FILE}"
)"
image_tag="$(
  awk -F= '$1 == "IMAGE_TAG" {print $2; exit}' "${ENV_FILE}"
)"

[[ "${env_version}" =~ ^[0-9a-f]{40}$ ]] || {
  echo "production.env APP_VERSION 不是完整 Git SHA：${env_version}" >&2
  exit 1
}

[[ "${image_tag}" == "${env_version}" ]] || {
  echo "production.env APP_VERSION 与 IMAGE_TAG 不一致，拒绝无构建重建" >&2
  echo "APP_VERSION=${env_version}" >&2
  echo "IMAGE_TAG=${image_tag}" >&2
  exit 1
}

for service in "${SERVICES[@]}"; do
  container="${PROJECT}-${service}-1"
  revision="$(
    docker inspect "${container}" \
      --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      2>/dev/null || true
  )"

  [[ "${revision}" != "<no value>" ]] || revision=""
  [[ -n "${revision}" ]] || {
    echo "无法读取 ${container} 的镜像 revision" >&2
    exit 1
  }

  [[ "${revision}" == "${env_version}" ]] || {
    echo "${container} 镜像版本与 production.env 不一致，拒绝无构建重建" >&2
    echo "production.env APP_VERSION=${env_version}" >&2
    echo "当前镜像 revision=${revision}" >&2
    exit 1
  }
done

release_dir="/data/mini_program/releases/${env_version}"
[[ -f "${release_dir}/deploy/compose.yml" ]] || {
  echo "发布目录不存在或不完整：${release_dir}" >&2
  exit 1
}

echo "发布目录：${release_dir}"
echo "环境文件：${ENV_FILE}"
echo "镜像版本：${env_version}"

"${SCRIPT_DIR}/production-compose.sh" config --quiet

if [[ "${check_only}" == true ]]; then
  echo "配置和版本检查通过；未重新创建容器"
  exit 0
fi

"${SCRIPT_DIR}/production-compose.sh" up -d \
  --no-deps \
  --no-build \
  --force-recreate \
  --wait \
  --wait-timeout "${WAIT_TIMEOUT}" \
  "${SERVICES[@]}"

"${SCRIPT_DIR}/production-compose.sh" ps

echo "Backend、EAP、Admin 已使用当前 production.env 重新创建；MSSQL 未改动"
