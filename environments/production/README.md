# Docker production 环境

- Compose project：`mini-production`
- 规划域名：https://eap.ji-psy.com、https://admin.ji-psy.com
- Backend loopback：`127.0.0.1:28000`
- EAP loopback：`127.0.0.1:23000`
- Admin loopback：`127.0.0.1:23001`
- Database：独立容器 `mini-production-mssql-1`、库 `lxxlBuild_production`
- 真实密钥：`production.env`（0600，禁止提交）

与 `mini-dev` / `mini-test` 隔离：不同 project、网络、端口、数据目录、数据库。  
**不要**把 `dev.env` / `test.env` 复制成 `production.env`。  
**不要**连宿主机 `1433` 上的独立 `mssql-server`（正式 systemd 站在用那套，库名也叫 `lxxlBuild_test`）。

当前 `eap.ji-psy.com` / `admin.ji-psy.com` 仍由 systemd `mini-test-*` 承载。  
本目录只准备 Docker 生产栈；**切 Nginx 是另一步**，脚本不会自动切。

## 首次准备（只做一次）

```bash
cd /data/mini_program/environments/production

# 数据目录
sudo /data/mini_program/releases/$(awk -F= '$1=="APP_VERSION"{print $2}' production.env)/deploy/scripts/prepare-data-dirs.sh \
  --env-file /data/mini_program/environments/production/production.env --apply

# 先看计划，再真正建独立 SQL 和 lxxlBuild_production
./bootstrap-production-db.sh
./bootstrap-production-db.sh --apply
```

`AUTO_MIGRATE_SCHEMA` 必须保持 `false`。`db-init` 只用于首次建空库。

## 把当前 test 版本部署到 production

不能直接复用 `mini-test-admin/eap` 镜像，前端 `NEXT_PUBLIC_*` 已按 test 域名烘焙。  
脚本会用 **同一个 Git SHA 的 release 源码**，按生产域名重建 `mini-production-*` 镜像。

```bash
cd /data/mini_program/environments/production

# 先看计划：读取当前 mini-test 运行 SHA
./promote-from-test.sh

# 更新 production.env、构建、只切换 backend/admin/eap
./promote-from-test.sh --apply
```

流程：

1. 读取 `mini-test-backend/admin/eap` 的健康状态和 OCI revision
2. 确认 `/data/mini_program/releases/<SHA>` 存在
3. 校验 `production.env` 仍指向生产域名和 `lxxlBuild_production`
4. 构建 `mini-production-backend/admin/eap:<SHA>`
5. `compose up --no-deps --no-build` 三个应用
6. loopback health 检查（`23000` / `23001` / `28000`）

不触碰 `mini-production-mssql-1`，不切换正式域名 Nginx。

## 更新 production 数据库结构

只改 **Docker production** 里的 `mini-production-mssql-1` / `lxxlBuild_production`。

```bash
cd /data/mini_program/environments/production

# 1. 只读预检（量表三表，不改库）
./production-compose.sh --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --preflight

# 2. 通用业务表：ensure_schema.py
./production-compose.sh --profile database-init run --rm --no-deps migrate

# 3. 量表三表：必须带精确库名二次确认
./production-compose.sh --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --apply --confirm-database lxxlBuild_production
```

`--no-deps` 不能省略。改完后：

```bash
./production-compose.sh up -d --no-deps --no-build --wait backend
```

## 常用命令

```bash
cd /data/mini_program/environments/production

./production-compose.sh ps
./production-compose.sh logs --tail 100 backend
./recreate-production-apps.sh          # 用当前 production 镜像强制重建应用
./rollback-production.sh               # 只停止三个应用
```

禁止 `./production-compose.sh down -v`，否则会删除独立生产数据库卷。

## 正式域名切流（单独操作，默认不做）

`nginx/production.conf` 会把 `eap.ji-psy.com` / `admin.ji-psy.com` 指到 Docker `23000/23001/28000`。  
启用前必须先停 systemd `mini-test-backend/eap/admin`，否则和现网冲突。

验收 Docker 栈本身用 loopback，不必先切域名：

```bash
curl -fsS http://127.0.0.1:28000/health/ready
curl -fsS http://127.0.0.1:23000/health
curl -fsS http://127.0.0.1:23001/health
```
