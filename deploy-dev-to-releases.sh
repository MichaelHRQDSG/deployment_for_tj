#!/usr/bin/env bash
# 从 GitHub origin/dev 最新提交，在 /data/mini_program/releases/<SHA> 创建发布目录。
#
# 对齐 DEPLOYMENT_NOTES.md「从 GitHub 获取新版本 / 创建新发布目录 / 更新环境文件」。
# 默认只 dry-run；加 --apply 才会 fetch、改 worktree、写 test.env。
# 加 --start-apps 才会在新 release 上构建并启动 Docker test 应用（backend/eap/admin）。
#
# 用法：
#   ./deploy-dev-to-releases.sh                         # dry-run
#   ./deploy-dev-to-releases.sh --apply                 # 仅落盘 release + 更新 test.env
#   ./deploy-dev-to-releases.sh --apply --start-apps    # 落盘后构建并启动 mini-test 应用
#   ./deploy-dev-to-releases.sh --apply --start-apps --skip-smoke
#
# 不操作：mssql 数据卷、systemd 旧环境、production.env（本机当前无该文件）。

set -Eeuo pipefail

BASE="/data/mini_program"
REPO="${BASE}/WeChat-Appointment-Mini-Program"
RELEASES_ROOT="${BASE}/releases"
BRANCH="dev"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"

apply=false
start_apps=false
skip_smoke=false
skip_fetch=false

usage() {
  cat <<'EOF'
用法：
  ./deploy-dev-to-releases.sh [选项]

选项：
  --apply         真正执行：fetch、创建/校验 release worktree、复制并改写 test.env
  --start-apps    在 --apply 后，于新 release 执行 deploy.sh --environment test --build --apply
  --skip-smoke    启动应用时跳过公网冒烟（需同时 --start-apps）
  --skip-fetch    不访问远程，直接使用本地已有的 origin/dev
  -h, --help      显示帮助

环境变量：
  WAIT_TIMEOUT    传给 deploy.sh 的等待秒数（DEPLOY_WAIT_TIMEOUT），默认 180
  OPS_CONFIRMATION
                  非交互启动应用时需设为：DEPLOY test
EOF
}

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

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

update_env_version() {
  local env_file="$1"
  local sha="$2"
  SHA="${sha}" ENV_FILE="${env_file}" python3 - <<'PY'
import os
import re
from pathlib import Path

path = Path(os.environ["ENV_FILE"])
sha = os.environ["SHA"]
text = path.read_text(encoding="utf-8")

for key in ("APP_VERSION", "VCS_REF", "IMAGE_TAG"):
    text, count = re.subn(
        rf"(?m)^{key}=.*$",
        f"{key}={sha}",
        text,
        count=1,
    )
    if count != 1:
        raise SystemExit(f"{key} missing or duplicated: {path}")

path.write_text(text, encoding="utf-8")
PY
  chmod 600 "${env_file}"
}

find_previous_test_env() {
  local candidate=""

  if command -v docker >/dev/null 2>&1 \
    && docker inspect mini-test-backend-1 >/dev/null 2>&1; then
    candidate="$(
      docker inspect mini-test-backend-1 \
        --format '{{index .Config.Labels "com.docker.compose.project.environment_file"}}' \
        2>/dev/null || true
    )"
    if [[ -n "${candidate}" && -f "${candidate}" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  fi

  # 回退：按修改时间找最近一份真实 test.env
  local newest=""
  local path
  for path in "${RELEASES_ROOT}"/*/deploy/env/test.env; do
    [[ -f "${path}" ]] || continue
    if [[ -z "${newest}" || "${path}" -nt "${newest}" ]]; then
      newest="${path}"
    fi
  done
  [[ -n "${newest}" ]] || return 1
  printf '%s\n' "${newest}"
}

detach_dev_worktrees() {
  local line path branch path_sha
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    path="${line%% *}"
    branch="$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' <<<"${line}")"
    [[ "${branch}" == "dev" ]] || continue

    path_sha="$(git -C "${path}" rev-parse HEAD)"
    # 目标 release 已正确停在 SHA 且占用 dev：保留，后续只校验
    if [[ "${path}" == "${RELEASE}" && "${path_sha}" == "${SHA}" ]]; then
      continue
    fi

    info "发现占用 dev 分支的 worktree：${path} (HEAD=${path_sha})"
    if [[ -n "$(git -C "${path}" status --porcelain)" ]]; then
      die "worktree 有未提交改动，拒绝自动 detach：${path}"
    fi
    if [[ "${apply}" == true ]]; then
      info "将 ${path} 转为 detached HEAD @ ${path_sha}"
      git -C "${path}" switch --detach "${path_sha}"
    else
      info "DRY-RUN：将执行 git -C ${path} switch --detach ${path_sha}"
    fi
  done < <(git -C "${REPO}" worktree list)
}

info "Git 主目录：${REPO}"
info "分支：origin/${BRANCH}"

if [[ "${skip_fetch}" == true ]]; then
  info "跳过 fetch，使用本地 origin/${BRANCH}"
else
  if [[ "${apply}" == true ]]; then
    info "fetch origin ${BRANCH}"
    GIT_TERMINAL_PROMPT=0 git -C "${REPO}" fetch --prune origin "${BRANCH}"
  else
    info "DRY-RUN：将执行 git -C ${REPO} fetch --prune origin ${BRANCH}"
    # dry-run 仍尽量用已有 origin/dev；没有则提示需要 --apply 才能 fetch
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

PREV_ENV=""
if PREV_ENV="$(find_previous_test_env)"; then
  info "将复制 test.env 来源：${PREV_ENV}"
else
  die "找不到可复制的上一份 deploy/env/test.env"
fi

if [[ "${PREV_ENV}" == "${RELEASE}/deploy/env/test.env" ]]; then
  warn "上一份 test.env 已在目标 release 内；仍会校验并改写版本字段"
fi

info "当前 worktree 列表："
git -C "${REPO}" worktree list

detach_dev_worktrees

if [[ -e "${RELEASE}" ]]; then
  [[ -d "${RELEASE}" ]] || die "目标路径存在但不是目录：${RELEASE}"
  info "release 目录已存在"
  if [[ -n "$(git -C "${RELEASE}" status --porcelain)" ]]; then
    die "已存在 release 工作区不干净：${RELEASE}"
  fi
  existing_sha="$(git -C "${RELEASE}" rev-parse HEAD)"
  if [[ "${existing_sha}" != "${SHA}" ]]; then
    warn "目录名对应 ${SHA}，但当前 HEAD=${existing_sha}；将重置到目标 SHA"
    if [[ "${apply}" == true ]]; then
      git -C "${REPO}" branch -f dev "${SHA}"
      git -C "${RELEASE}" switch -C dev "${SHA}"
    else
      info "DRY-RUN：将执行 git -C ${RELEASE} switch -C dev ${SHA}"
    fi
  else
    current_branch="$(git -C "${RELEASE}" symbolic-ref -q --short HEAD || true)"
    if [[ "${current_branch}" != "dev" ]]; then
      if [[ "${apply}" == true ]]; then
        info "已存在目录非 dev 分支检出，切换为 dev @ ${SHA}"
        git -C "${REPO}" branch -f dev "${SHA}"
        git -C "${RELEASE}" switch -C dev "${SHA}"
      else
        info "DRY-RUN：将执行 git -C ${RELEASE} switch -C dev ${SHA}"
      fi
    else
      info "已存在目录 HEAD 与分支均正确，不覆盖"
    fi
  fi
else
  if [[ "${apply}" == true ]]; then
    info "创建 worktree：${RELEASE} @ dev (${SHA})"
    git -C "${REPO}" branch -f dev "${SHA}"
    git -C "${REPO}" worktree add "${RELEASE}" dev
  else
    info "DRY-RUN：将执行"
    info "  git -C ${REPO} branch -f dev ${SHA}"
    info "  git -C ${REPO} worktree add ${RELEASE} dev"
  fi
fi

if [[ "${apply}" == true ]]; then
  test "$(git -C "${RELEASE}" rev-parse HEAD)" = "${SHA}" \
    || die "release HEAD 校验失败"
  test -z "$(git -C "${RELEASE}" status --porcelain)" \
    || die "release 工作区不干净"
  info "release HEAD 校验通过：$(git -C "${RELEASE}" rev-parse --short HEAD)"
fi

TARGET_ENV="${RELEASE}/deploy/env/test.env"
if [[ "${apply}" == true ]]; then
  mkdir -p "${RELEASE}/deploy/env"
  if [[ "${PREV_ENV}" != "${TARGET_ENV}" ]]; then
    install -m 600 "${PREV_ENV}" "${TARGET_ENV}"
    info "已复制 test.env -> ${TARGET_ENV}"
  fi
  update_env_version "${TARGET_ENV}" "${SHA}"
  info "已更新版本字段："
  grep -E '^(APP_ENV|APP_VERSION|VCS_REF|IMAGE_TAG|DB_NAME)=' "${TARGET_ENV}"
else
  info "DRY-RUN：将复制 ${PREV_ENV} -> ${TARGET_ENV} 并改写 APP_VERSION/VCS_REF/IMAGE_TAG=${SHA}"
fi

if [[ "${start_apps}" == false ]]; then
  if [[ "${apply}" == true ]]; then
    info "发布目录已就绪。如需构建并启动 Docker test 应用，请再执行："
    info "  $0 --apply --start-apps"
    info "或手动："
    info "  cd ${RELEASE} && ./deploy/scripts/deploy.sh --environment test --build"
    info "  cd ${RELEASE} && OPS_CONFIRMATION='DEPLOY test' ./deploy/scripts/deploy.sh --environment test --build --apply"
  else
    info "DRY-RUN 完成；确认后执行：$0 --apply"
  fi
  exit 0
fi

# ---- 启动 Docker test 应用 ----
command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker info >/dev/null 2>&1 || die "无法访问 Docker daemon"
[[ -x "${RELEASE}/deploy/scripts/deploy.sh" ]] \
  || die "缺少可执行脚本：${RELEASE}/deploy/scripts/deploy.sh"

deploy_args=(--environment test --build --apply)
if [[ "${skip_smoke}" == true ]]; then
  deploy_args+=(--skip-smoke)
fi

info "开始在新 release 上部署 Docker test 应用"
info "工作目录：${RELEASE}"
(
  cd "${RELEASE}"
  export DEPLOY_WAIT_TIMEOUT="${WAIT_TIMEOUT}"
  if [[ -z "${OPS_CONFIRMATION:-}" ]]; then
    if [[ -t 0 ]]; then
      warn "将提示输入确认短语：DEPLOY test"
    else
      die "非交互执行 --start-apps 时请设置：OPS_CONFIRMATION='DEPLOY test'"
    fi
  fi
  ./deploy/scripts/deploy.sh "${deploy_args[@]}"
)

info "dev -> releases 部署流程完成：${SHA}"
info "访问：https://test.eap.ji-psy.com  https://test.admin.ji-psy.com"
