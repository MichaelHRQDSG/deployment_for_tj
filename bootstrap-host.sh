#!/usr/bin/env bash
# 在新机器上把本仓库恢复成可部署的 /data/mini_program 布局。
# 不创建数据库数据，不写入真实密钥。
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE="/data/mini_program"
SHA="$(tr -d '[:space:]' < "${ROOT}/APP_VERSION")"

if [[ "${ROOT}" != "${BASE}" ]]; then
  printf '请把仓库克隆到 %s 后再执行。\n当前目录：%s\n' "${BASE}" "${ROOT}" >&2
  printf 'git clone https://github.com/MichaelHRQDSG/deployment_for_tj.git %s\n' "${BASE}" >&2
  exit 1
fi

[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || {
  echo "APP_VERSION 不是完整 Git SHA" >&2
  exit 1
}

APP="${BASE}/WeChat-Appointment-Mini-Program"
BUNDLE="${BASE}/bundles/wechat-appointment-dev.bundle"
[[ -f "${BUNDLE}" ]] || {
  echo "缺少代码包：${BUNDLE}" >&2
  exit 1
}

if [[ ! -d "${APP}/.git" ]]; then
  git -C "${APP}" init -b main
  git -C "${APP}" fetch "${BUNDLE}" 'refs/remotes/origin/dev:refs/heads/dev'
  git -C "${APP}" checkout -f dev
fi

HEAD="$(git -C "${APP}" rev-parse HEAD)"
[[ "${HEAD}" == "${SHA}" ]] || {
  echo "代码版本是 ${HEAD}，期望 ${SHA}" >&2
  exit 1
}

REL="${BASE}/releases/${SHA}"
if [[ ! -e "${REL}/.git" ]]; then
  mkdir -p "${BASE}/releases"
  git -C "${APP}" worktree add --detach "${REL}" "${SHA}"
fi
[[ -f "${REL}/deploy/compose.yml" ]] || {
  echo "发布目录缺少 deploy/compose.yml：${REL}" >&2
  exit 1
}

for spec in dev:dev.env test:test.env production:production.env; do
  env_name="${spec%%:*}"
  file_name="${spec##*:}"
  target="${BASE}/environments/${env_name}/${file_name}"
  example="${target}.example"
  if [[ ! -f "${target}" ]]; then
    install -m 600 "${example}" "${target}"
    printf '已生成 %s。请把其中的 CHANGE_ME 换成该环境的真实密钥，再 chmod 600。\n' "${target}"
  fi
done

cat <<EOF
代码 ${SHA} 已挂到 ${REL}。

启动前还需要：
1. 填好 environments/dev/dev.env、environments/test/test.env、environments/production/production.env 里的 CHANGE_ME。
2. 按 env 中的路径放好微信支付证书。本仓库不含证书和数据库数据。
3. 准备数据目录：
   sudo ${REL}/deploy/scripts/prepare-data-dirs.sh --env-file ${BASE}/environments/dev/dev.env --apply
   对 test.env、production.env 各执行一次。
4. 安装 nginx/sites-available 下的站点，以及 nginx/snippets/wechat-biz-domain-verify.conf，再申请证书。
   中建企业站还要安装 systemd/zhongjian-eap-site@.service，并在 EAP_project_site/zhongjian_site 执行 npm ci 和 ./scripts/corp-build.sh all。Node.js 22 放在 ${BASE}/runtime/node。
5. 每个环境先启动数据库，再迁移，再构建应用。不要执行 docker compose down -v。

dev：
  cd ${BASE}/environments/dev
  ./dev-compose.sh up -d mssql
  ./dev-compose.sh --profile database-init run --rm --no-deps migrate
  ./dev-compose.sh up -d --build --no-deps --wait backend admin eap

test、production 分别使用 test-compose.sh、production-compose.sh，生产库首次初始化用 bootstrap-production-db.sh。
EOF
