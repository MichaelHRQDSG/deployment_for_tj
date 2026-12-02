#!/usr/bin/env bash
# 从 GitHub origin/dev 最新提交，创建 /data/mini_program/releases/<SHA>，
# 并更新 Docker mini-dev 环境（environments/dev/dev.env）。
#
# 风格对齐 /data/mini_program/deploy-dev-to-releases.sh（那个是 mini-test）。
# 默认只 dry-run；加 --apply 才会 fetch、改 worktree、改写 dev.env。
# 加 --start-apps 才会构建并启动 mini-dev 的 backend/eap/admin。
#
# 用法：
#   ./deploy-latest-dev.sh                         # dry-run
#   ./deploy-latest-dev.sh --apply                 # 落盘 release + 更新 dev.env
#   ./deploy-latest-dev.sh --apply --start-apps    # 再构建并启动 mini-dev 应用
#   ./deploy-latest-dev.sh --apply --start-apps --skip-smoke
#
# 不操作：mssql 数据卷、mini-test、production、GitHub Actions 网关。
# 旧的 Actions 手动入口已备份为：
#   deploy-latest-dev.actions-gateway.sh.bak

# sudo proxychains4 ./deploy-latest-dev.sh --apply --start-apps
# ./dev-compose.sh --profile database-init run --rm --no-deps migrate
set -Eeuo pipefail

BASE="/data/mini_program"
REPO="${BASE}/WeChat-Appointment-Mini-Program"
RELEASES_ROOT="${BASE}/releases"
DEV_ROOT="${BASE}/environments/dev"
ENV_FILE="${DEV_ROOT}/dev.env"
COMPOSE_HELPER="${DEV_ROOT}/dev-compose.sh"
BRANCH="dev"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"

apply=false
start_apps=false
skip_smoke=false
skip_fetch=false

usage() {
  cat <<'EOF'
用法：
  ./deploy-latest-dev.sh [选项]

选项：
  --apply         真正执行：fetch、创建/校验 release worktree、改写 dev.env
  --start-apps    在 --apply 后构建并启动 mini-dev backend/admin/eap
  --skip-smoke    启动应用后跳过健康检查（需同时 --start-apps）
  --skip-fetch    不访问远程，直接使用本地已有的 origin/dev
  -h, --help      显示帮助

环境变量：
  WAIT_TIMEOUT    compose --wait-timeout，默认 180
EOF
}

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

# Actions 创建的 release 可能是 root:root；对本机 release 路径显式放行。
git_in() {
  local repo="$1"
  shift
  git -c "safe.directory=${repo}" -C "${repo}" "$@"
}

while (($#)); do
  case "$1" in
    --apply) apply=true; shift ;;
    --start-apps) start_apps=true; shift ;;
    --skip-smoke) skip_smoke=true; shift ;;
    --skip-fetch) skip_fetch=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

[[ "${start_apps}" == false || "${apply}" == true ]] \
  || die "--start-apps 必须与 --apply 一起使用"
[[ "${skip_smoke}" == false || "${start_apps}" == true ]] \
  || die "--skip-smoke 必须与 --start-apps 一起使用"

command -v git >/dev/null 2>&1 || die "未找到 git"
command -v python3 >/dev/null 2>&1 || die "未找到 python3"
[[ -d "${REPO}/.git" || -f "${REPO}/.git" ]] || die "Git 主目录不存在：${REPO}"
[[ -d "${RELEASES_ROOT}" ]] || die "releases 目录不存在：${RELEASES_ROOT}"
[[ -f "${ENV_FILE}" ]] || die "缺少环境文件：${ENV_FILE}"
[[ -x "${COMPOSE_HELPER}" ]] || die "缺少可执行脚本：${COMPOSE_HELPER}"

update_dev_env_version() {
  local env_file="$1"
  local sha="$2"
  SHA="${sha}" ENV_FILE="${env_file}" python3 - <<'PY'
import os
import re
from pathlib import Path

path = Path(os.environ["ENV_FILE"])
sha = os.environ["SHA"]
text = path.read_text(encoding="utf-8")

replacements = {
    "APP_VERSION": sha,
    "VCS_REF": sha,
    "IMAGE_TAG": sha,
    "BACKEND_IMAGE": f"mini-dev-backend:{sha}",
    "ADMIN_IMAGE": f"mini-dev-admin:{sha}",
    "EAP_IMAGE": f"mini-dev-eap:{sha}",
}

for key, value in replacements.items():
    text, count = re.subn(
        rf"(?m)^{key}=.*$",
        f"{key}={value}",
        text,
        count=1,
    )
    if count != 1:
        raise SystemExit(f"{key} missing or duplicated: {path}")

path.write_text(text, encoding="utf-8")
PY
  chmod 600 "${env_file}"
}

run_smoke() {
  local failed=0
  local url
  for url in \
    "http://127.0.0.1:19000/health/ready" \
    "http://127.0.0.1:14000/health" \
    "http://127.0.0.1:14001/health" \
    "https://dev.eap.ji-psy.com/health" \
    "https://dev.admin.ji-psy.com/health"
  do
    if curl -fsS --max-time 20 "${url}" >/dev/null; then
      info "smoke OK：${url}"
    else
      warn "smoke FAIL：${url}"
      failed=1
    fi
  done
  [[ "${failed}" -eq 0 ]] || die "冒烟检查未全部通过"
}

info "Git 主目录：${REPO}"
info "分支：origin/${BRANCH}"
info "目标环境：mini-dev（${ENV_FILE}）"

if [[ "${skip_fetch}" == true ]]; then
  info "跳过 fetch，使用本地 origin/${BRANCH}"
else
  if [[ "${apply}" == true ]]; then
    info "fetch origin ${BRANCH}"
    GIT_TERMINAL_PROMPT=0 git -C "${REPO}" fetch --prune origin "${BRANCH}"
  else
    info "DRY-RUN：将执行 git -C ${REPO} fetch --prune origin ${BRANCH}"
    if ! git -C "${REPO}" rev-parse --verify "origin/${BRANCH}" >/dev/null 2>&1; then
      die "本地没有 origin/${BRANCH}；请加 --apply 执行 fetch，或先手动 fetch"
    fi
  fi
fi

SHA="$(git -C "${REPO}" rev-parse --verify "origin/${BRANCH}")"
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || die "无法解析 origin/${BRANCH} 完整 SHA"
RELEASE="${RELEASES_ROOT}/${SHA}"

info "目标 SHA：${SHA}"
info "目标目录：${RELEASE}"
git -C "${REPO}" --no-pager log -1 --oneline "${SHA}"
git -C "${REPO}" merge-base --is-ancestor "${SHA}" "origin/${BRANCH}" \
  || die "${SHA} 不是 origin/${BRANCH} 的祖先（异常）"

info "当前 worktree 列表："
git -C "${REPO}" worktree list

if [[ -e "${RELEASE}" ]]; then
  [[ -d "${RELEASE}" ]] || die "目标路径存在但不是目录：${RELEASE}"
  info "release 目录已存在"
  existing_sha="$(git_in "${RELEASE}" rev-parse HEAD)"
  # Actions 产物常为 root 只读 + detached；只要 HEAD 正确即可复用。
  if [[ "${existing_sha}" == "${SHA}" ]]; then
    info "已存在目录 HEAD 正确（可 detached），不覆盖：${existing_sha}"
  else
    if [[ ! -w "${RELEASE}" ]]; then
      die "已存在 release HEAD=${existing_sha} 且目录不可写，无法重置到 ${SHA}"
    fi
    if [[ -n "$(git_in "${RELEASE}" status --porcelain)" ]]; then
      die "已存在 release 工作区不干净：${RELEASE}"
    fi
    warn "目录名对应 ${SHA}，但当前 HEAD=${existing_sha}；将重置到目标 SHA"
    if [[ "${apply}" == true ]]; then
      git_in "${RELEASE}" switch --detach "${SHA}"
    else
      info "DRY-RUN：将执行 git -C ${RELEASE} switch --detach ${SHA}"
    fi
  fi
else
  if [[ "${apply}" == true ]]; then
    info "创建 worktree：${RELEASE} @ ${SHA}（detached）"
    git -C "${REPO}" worktree add --detach "${RELEASE}" "${SHA}"
  else
    info "DRY-RUN：将执行"
    info "  git -C ${REPO} worktree add --detach ${RELEASE} ${SHA}"
  fi
fi

if [[ "${apply}" == true ]]; then
  test "$(git_in "${RELEASE}" rev-parse HEAD)" = "${SHA}" \
    || die "release HEAD 校验失败"
  if [[ -w "${RELEASE}" ]]; then
    test -z "$(git_in "${RELEASE}" status --porcelain)" \
      || die "release 工作区不干净"
  else
    info "release 目录只读，跳过 porcelain 检查"
  fi
  info "release HEAD 校验通过：$(git_in "${RELEASE}" rev-parse --short HEAD)"
fi

if [[ "${apply}" == true ]]; then
  update_dev_env_version "${ENV_FILE}" "${SHA}"
  info "已更新版本字段："
  grep -E '^(APP_ENV|APP_VERSION|VCS_REF|IMAGE_TAG|BACKEND_IMAGE|ADMIN_IMAGE|EAP_IMAGE|DB_NAME)=' \
    "${ENV_FILE}"
else
  info "DRY-RUN：将改写 ${ENV_FILE} 中的 APP_VERSION/VCS_REF/IMAGE_TAG 与镜像标签为 ${SHA}"
fi

if [[ "${start_apps}" == false ]]; then
  if [[ "${apply}" == true ]]; then
    info "发布目录与 dev.env 已就绪。如需构建并启动 Docker mini-dev 应用，请再执行："
    info "  $0 --apply --start-apps"
    info "或手动："
    info "  cd ${DEV_ROOT} && ./dev-compose.sh build backend admin eap"
    info "  cd ${DEV_ROOT} && ./dev-compose.sh up -d --no-deps --wait backend admin eap"
  else
    info "DRY-RUN 完成；确认后执行：$0 --apply"
  fi
  exit 0
fi

command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker info >/dev/null 2>&1 || die "无法访问 Docker daemon"
[[ -f "${RELEASE}/deploy/compose.yml" ]] \
  || die "缺少 ${RELEASE}/deploy/compose.yml"

info "开始构建并启动 mini-dev 应用；不触碰 mssql"
(
  cd "${DEV_ROOT}"
  ./dev-compose.sh config --quiet
  ./dev-compose.sh build backend admin eap
  ./dev-compose.sh up -d \
    --no-deps \
    --wait \
    --wait-timeout "${WAIT_TIMEOUT}" \
    backend admin eap
  ./dev-compose.sh ps
)

if [[ "${skip_smoke}" == true ]]; then
  info "已跳过冒烟检查"
else
  info "执行 mini-dev 健康检查"
  run_smoke
fi

info "GitHub origin/dev -> mini-dev 部署完成：${SHA}"
info "访问：https://dev.eap.ji-psy.com  https://dev.admin.ji-psy.com"
