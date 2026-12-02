# WeChat Appointment Docker 日常发版手册

更新时间：2026-07-31

适用场景：GitHub `dev` 分支更新后，使用同一个 Git SHA 先更新 Docker test，
test 验收通过后再更新 Docker production。

详细设计和首次建库说明见发布目录中的 `deploy/OPERATIONS.md`。本文只保留日常发版步骤。

## 1. 环境说明

```text
Git 主目录：      /data/mini_program/WeChat-Appointment-Mini-Program
版本发布目录：    /data/mini_program/releases/<Git SHA>
test project：    mini-test
production：      mini-production
```

访问地址：

```text
test EAP：         https://test.eap.ji-psy.com
test Admin：       https://test.admin.ji-psy.com
production EAP：  https://eap.ji-psy.com
production Admin：https://admin.ji-psy.com
```

基本原则：

- 只发布已经合入 GitHub `dev` 的完整 40 位 SHA。
- test 和 production 必须使用同一个 SHA。
- 先执行 dry-run，确认后才追加 `--apply`。
- 普通发版不操作数据库；有 schema 变化时才执行备份和 `--migrate`。
- 不执行 `docker compose down -v`。
- 不把真实 `test.env`、`production.env` 提交到 Git。

## 2. 从 GitHub 获取新版本

```bash
export BASE=/data/mini_program
export REPO="$BASE/WeChat-Appointment-Mini-Program"

git -C "$REPO" fetch --prune origin dev

export SHA="$(git -C "$REPO" rev-parse --verify origin/dev)"
export RELEASE="$BASE/releases/$SHA"

printf 'SHA=%s\nRELEASE=%s\n' "$SHA" "$RELEASE"
git -C "$REPO" log -1 --oneline "$SHA"
git -C "$REPO" merge-base --is-ancestor "$SHA" origin/dev
```

确认：

- `SHA` 是准备发布的 GitHub `dev` 提交。
- GitHub PR、CI、单元测试和构建已通过。
- 已明确本次是否包含数据库 schema 变更。

## 3. 创建新发布目录

当前预检要求发布 worktree 使用 `dev` 分支。先查看：

```bash
git -C "$REPO" worktree list
```

把列表中所有标记为 `[dev]` 的旧 worktree 转为 detached HEAD。对每个路径执行：

```bash
export OLD_RELEASE="/data/mini_program/releases/<当前运行SHA>"

test -z "$(git -C "$OLD_RELEASE" status --porcelain)"
export OLD_SHA="$(git -C "$OLD_RELEASE" rev-parse HEAD)"
git -C "$OLD_RELEASE" switch --detach "$OLD_SHA"
```

再次执行 `git worktree list`，确认没有遗留 `[dev]` 后创建新目录：

```bash
git -C "$REPO" branch -f dev "$SHA"
git -C "$REPO" worktree add "$RELEASE" dev

test "$(git -C "$RELEASE" rev-parse HEAD)" = "$SHA"
test -z "$(git -C "$RELEASE" status --porcelain)"
```

如果 `$RELEASE` 已存在，不要覆盖，只验证：

```bash
test "$(git -C "$RELEASE" rev-parse HEAD)" = "$SHA"
test -z "$(git -C "$RELEASE" status --porcelain)"
```

禁止在 release 目录中执行 `git pull`。

## 4. 更新环境文件版本号

定义一个只更新版本字段的函数：

```bash
update_env_version() {
  local env_file="$1"
  SHA="$SHA" ENV_FILE="$env_file" python3 - <<'PY'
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
  chmod 600 "$env_file"
}
```

## 5. 更新 test

### 5.1 复制 test 配置

从上一 test 发布目录复制真实配置：

```bash
install -m 600 \
  "$OLD_RELEASE/deploy/env/test.env" \
  "$RELEASE/deploy/env/test.env"

update_env_version "$RELEASE/deploy/env/test.env"
```

进入新版本：

```bash
cd "$RELEASE"
```

检查版本字段，不要输出完整环境文件：

```bash
grep -E '^(APP_ENV|APP_VERSION|VCS_REF|IMAGE_TAG|DB_NAME)=' \
  deploy/env/test.env
```

应满足：

```text
APP_ENV=test
APP_VERSION=<本次SHA>
VCS_REF=<本次SHA>
IMAGE_TAG=<本次SHA>
DB_NAME=lxxlBuild_test
```

### 5.2 无数据库迁移

先 dry-run：

```bash
./deploy/scripts/deploy.sh --environment test --build
```

确认无误后：

```bash
./deploy/scripts/deploy.sh \
  --environment test \
  --build \
  --apply
```

输入：

```text
DEPLOY test
```

### 5.3 有数据库迁移

先备份 test 数据库：

```bash
./deploy/scripts/backup-mssql.sh \
  --environment test \
  --database lxxlBuild_test

./deploy/scripts/backup-mssql.sh \
  --environment test \
  --database lxxlBuild_test \
  --execute
```

确认备份文件已生成：

```bash
ls -lh /data/mini_program/backups/test
```

再部署：

```bash
# dry-run
./deploy/scripts/deploy.sh \
  --environment test \
  --build \
  --migrate

# 正式执行
./deploy/scripts/deploy.sh \
  --environment test \
  --build \
  --migrate \
  --apply
```

输入：

```text
DEPLOY test
MIGRATE DATABASE test
```

## 6. test 验收

检查容器：

```bash
docker compose ls

docker compose \
  --project-name mini-test \
  --file deploy/compose.yml \
  --file deploy/compose.test.yml \
  --env-file deploy/env/test.env \
  ps
```

三个应用容器和 SQL Server 都应为 healthy。

执行自动冒烟：

```bash
./deploy/scripts/smoke.sh \
  --environment test \
  --expected-version "$SHA" \
  --public-ip 124.221.56.121 \
  --run
```

检查镜像版本：

```bash
docker image inspect \
  "mini-test-backend:$SHA" \
  "mini-test-admin:$SHA" \
  "mini-test-eap:$SHA" \
  --format '{{index .RepoTags 0}} revision={{index .Config.Labels "org.opencontainers.image.revision"}}'
```

人工至少验证：

- [ ] EAP 和 Admin 登录。
- [ ] 来访者、咨询师、排班和咨询室。
- [ ] 预约、代理预约及订单状态。
- [ ] 量表作答、报告、分享和扫码。
- [ ] 上传和下载。
- [ ] Mock 短信和模拟支付。
- [ ] 浏览器控制台无 error。
- [ ] Nginx、Backend、EAP、Admin 日志无持续 5xx。

日志：

```text
/data/mini_program/logs/test
/data/mini_program/logs/test/nginx
```

test 未通过时禁止继续 production。

## 7. 更新 production

production 必须继续使用 test 已验收的同一个 SHA：

```bash
cd "$RELEASE"
test "$(git rev-parse HEAD)" = "$SHA"
test -z "$(git status --porcelain)"
```

### 7.1 复制 production 配置

已有 production 时：

```bash
export OLD_PROD_RELEASE="/data/mini_program/releases/<上一production的SHA>"

install -m 600 \
  "$OLD_PROD_RELEASE/deploy/env/production.env" \
  "$RELEASE/deploy/env/production.env"

update_env_version "$RELEASE/deploy/env/production.env"
```

首次 production 部署时：

```bash
install -m 600 \
  deploy/env/production.env.example \
  deploy/env/production.env
```

首次使用必须人工填写全部 production 密钥，并将三个版本字段设为 `$SHA`。

检查非敏感字段：

```bash
grep -E '^(APP_ENV|APP_VERSION|VCS_REF|IMAGE_TAG|DB_NAME|ENABLE_API_DOCS|AUTO_MIGRATE_SCHEMA|ALLOW_DEV_LOGIN|ALLOW_SIMULATED_PAYMENT|SMS_MOCK)=' \
  deploy/env/production.env
```

必须满足：

```text
APP_ENV=production
APP_VERSION=<本次SHA>
VCS_REF=<本次SHA>
IMAGE_TAG=<本次SHA>
DB_NAME=lxxlBuild_production
ENABLE_API_DOCS=false
AUTO_MIGRATE_SCHEMA=false
ALLOW_DEV_LOGIN=false
ALLOW_SIMULATED_PAYMENT=false
SMS_MOCK=false
```

同时确认：

- production 密钥与 test 完全不同。
- `MSSQL_IMAGE` 固定为完整 `@sha256:...` digest。
- 微信登录、支付、短信和回调地址使用正式配置。
- production 数据库备份和回滚版本已确认。

如果 `mini-production` 尚未创建，这不是普通更新。先准备目录：

```bash
sudo ./deploy/scripts/prepare-data-dirs.sh \
  --env-file deploy/env/production.env

sudo ./deploy/scripts/prepare-data-dirs.sh \
  --env-file deploy/env/production.env \
  --apply
```

然后按照 `deploy/OPERATIONS.md` 的首次部署流程执行：

```bash
# dry-run
./deploy/scripts/deploy.sh \
  --environment production \
  --build \
  --include-database \
  --initialize-database \
  --migrate \
  --provision-runtime-db-user

# 获得数据库变更批准后执行
./deploy/scripts/deploy.sh \
  --environment production \
  --build \
  --include-database \
  --initialize-database \
  --migrate \
  --provision-runtime-db-user \
  --apply
```

首次创建完成后再按下面的日常更新步骤操作。

### 7.2 无数据库迁移

```bash
# dry-run
./deploy/scripts/deploy.sh \
  --environment production \
  --build

# 正式执行
./deploy/scripts/deploy.sh \
  --environment production \
  --build \
  --apply
```

输入：

```text
DEPLOY production
```

### 7.3 有数据库迁移

先备份：

```bash
./deploy/scripts/backup-mssql.sh \
  --environment production \
  --database lxxlBuild_production

./deploy/scripts/backup-mssql.sh \
  --environment production \
  --database lxxlBuild_production \
  --execute
```

确认 `/data/mini_program/backups/production` 中已生成备份，再执行：

```bash
# dry-run
./deploy/scripts/deploy.sh \
  --environment production \
  --build \
  --migrate

# 正式执行
./deploy/scripts/deploy.sh \
  --environment production \
  --build \
  --migrate \
  --apply
```

输入：

```text
DEPLOY production
MIGRATE DATABASE production
```

## 8. production 验收

```bash
docker compose \
  --project-name mini-production \
  --file deploy/compose.yml \
  --file deploy/compose.production.yml \
  --env-file deploy/env/production.env \
  ps

./deploy/scripts/smoke.sh \
  --environment production \
  --expected-version "$SHA" \
  --public-ip 124.221.56.121 \
  --run
```

检查：

```bash
curl -fsS https://eap.ji-psy.com/health
curl -fsS https://admin.ji-psy.com/health
curl -fsS https://eap.ji-psy.com/healthz
```

人工验证正式登录、预约、量表、短信和支付流程，并检查：

```text
/data/mini_program/logs/production
/data/mini_program/logs/production/nginx
```

## 9. 回滚

回滚只切换 Backend、Admin、EAP 镜像，不回滚数据库和持久化文件。

```bash
export ROLLBACK_SHA="<上一版本40位SHA>"

# 先 dry-run
./deploy/scripts/rollback.sh \
  --environment production \
  --target "$ROLLBACK_SHA"

# 确认后执行
./deploy/scripts/rollback.sh \
  --environment production \
  --target "$ROLLBACK_SHA" \
  --apply
```

test 回滚时把 `production` 改为 `test`。

如果本次已经执行数据库迁移，必须先确认旧应用是否兼容新 schema；不兼容时不能直接执行
应用回滚，数据库恢复需要单独审批。

## 10. 发布记录

每次发布在以下位置新增记录：

```text
/data/mini_program/deployments/<SHA>.md
```

至少记录：

- Git SHA 和对应 GitHub PR。
- test、production 发布时间。
- 三个应用镜像 ID 和 revision。
- 是否执行迁移及备份文件名。
- 自动 smoke 和人工验收结果。
- 上一版本 SHA 和回滚结果。

建议保留当前版本及最近两个可回滚版本，不要删除仍在运行或仍需回滚的 release 目录和镜像。
