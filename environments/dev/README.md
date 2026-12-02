# Docker dev 环境

- Compose project：`mini-dev`
- Release：`fae41671c0eb65fcc727833771c9c490473c81c5`
- EAP：https://dev.eap.ji-psy.com
- Admin：https://dev.admin.ji-psy.com
- Backend loopback：`127.0.0.1:19000`
- EAP loopback：`127.0.0.1:14000`
- Admin loopback：`127.0.0.1:14001`
- Database：独立容器 `mini-dev-mssql-1`、卷 `mini-dev_mssql-data`、库 `lxxlBuild_dev`
- 真实密钥：`dev.env`（0600，禁止提交）

## 常用命令

```bash
cd /data/mini_program/environments/dev

./dev-compose.sh ps
./dev-compose.sh logs --tail 100 backend
./dev-compose.sh restart backend admin eap
./rollback-dev.sh
```

停止整个 dev 项目但保留数据卷：

```bash
./dev-compose.sh down
```

禁止执行 `down -v`，否则会删除独立 dev 数据库卷。

## 更新版本

推荐用与 `deploy-dev-to-releases.sh` 同风格的手动入口：

```bash
cd /data/mini_program/environments/dev

# 先看计划
./deploy-latest-dev.sh

# 落盘 release + 更新 dev.env
./deploy-latest-dev.sh --apply

# 构建并启动 mini-dev 应用（不碰 mssql）
./deploy-latest-dev.sh --apply --start-apps
```

该脚本会：

1. fetch GitHub `origin/dev`
2. 创建 `/data/mini_program/releases/<SHA>`
3. 更新本目录 `dev.env` 的版本与镜像标签
4. 可选构建并启动 Backend / Admin / EAP

旧的 Actions 网关手动入口已备份为 `deploy-latest-dev.actions-gateway.sh.bak`。

也可手工操作：先确保 `/data/mini_program/releases/<SHA>` 已存在且干净，再更新 `dev.env`：

```dotenv
APP_VERSION=<SHA>
VCS_REF=<SHA>
IMAGE_TAG=<SHA>
BACKEND_IMAGE=mini-dev-backend:<SHA>
ADMIN_IMAGE=mini-dev-admin:<SHA>
EAP_IMAGE=mini-dev-eap:<SHA>
```

随后构建并重建应用；普通更新不重建 `mssql`：

```bash
./dev-compose.sh build backend admin eap
./dev-compose.sh up -d --no-deps --wait backend admin eap
```
