# Docker test 环境

- Compose project：`mini-test`
- EAP：https://test.eap.ji-psy.com
- Admin：https://test.admin.ji-psy.com
- Backend loopback：`127.0.0.1:18000`
- EAP loopback：`127.0.0.1:13000`
- Admin loopback：`127.0.0.1:13001`
- Database：独立容器 `mini-test-mssql-1`、库 `lxxlBuild_test`
- 真实密钥：`test.env`（0600，禁止提交）

与 `mini-dev` 隔离：不同 project、网络、端口、数据目录、数据库。不要把 `dev.env` 复制成 `test.env`。

## 把当前 dev 版本部署到 test

不能直接复用 `mini-dev-admin/eap` 镜像，前端 `NEXT_PUBLIC_*` 已按 dev 域名烘焙。脚本会用 **同一个 Git SHA 的 release 源码**，按 test 域名重建 `mini-test-*` 镜像。

```bash
cd /data/mini_program/environments/test

# 先看计划：读取当前 mini-dev 运行 SHA
./promote-from-dev.sh

# 更新 test.env、构建、只切换 backend/admin/eap
./promote-from-dev.sh --apply
```

流程：

1. 读取 `mini-dev-backend/admin/eap` 的健康状态和 OCI revision
2. 确认 `/data/mini_program/releases/<SHA>` 存在
3. 校验 `test.env` 仍指向 test 域名和 `lxxlBuild_test`
4. 构建 `mini-test-backend/admin/eap:<SHA>`
5. `compose up --no-deps --no-build` 三个应用
6. 公网 health 检查

不触碰 `mini-test-mssql-1`，`AUTO_MIGRATE_SCHEMA` 保持 `false`。
新版本若改了表结构，晋级应用之后再单独执行下一节，不要把迁移绑进 `--apply`。

## 更新 test 数据库结构

只改 **Docker test** 里的 `mini-test-mssql-1` / `lxxlBuild_test`。  
不要连宿主机 `1433` 上的独立 `mssql-server`（正式站也叫 `lxxlBuild_test`，不是同一套库）。  
`AUTO_MIGRATE_SCHEMA` 必须保持 `false`；不要跑 `db-init`（那是首次建库）。

迁移用当前 `test.env` 的 `BACKEND_IMAGE`（即刚晋级的 SHA）。先保证应用镜像已构建，再改表：

```bash
cd /data/mini_program/environments/test

# 0. MSSQL 已在跑时跳过；未启动才执行
./test-compose.sh up -d --wait mssql

# 1. 只读预检（量表三表，不改库）
./test-compose.sh --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --preflight

# 2. 通用业务表：ensure_schema.py（补表/补列）
./test-compose.sh --profile database-init run --rm --no-deps migrate

# 3. 量表三表：必须带精确库名二次确认
./test-compose.sh --profile database-init run --rm --no-deps migrate \
  python migrate_assessment_tables.py --apply --confirm-database lxxlBuild_test
```

`--no-deps` 不能省略：Compose 里 `migrate` 依赖 `db-init`，去掉会连带建库。  
步骤 2 的默认命令是 `python ensure_schema.py`，不会创建受控量表表；量表只能走步骤 1/3。

改完后重启 backend 让连接看到新结构（不重建库）：

```bash
./test-compose.sh up -d --no-deps --no-build --wait backend
```

## 常用命令

```bash
cd /data/mini_program/environments/test

./test-compose.sh ps
./test-compose.sh logs --tail 100 backend
./recreate-test-apps.sh          # 用当前 test 镜像强制重建应用
./rollback-test.sh               # 只停止三个应用
```

禁止 `./test-compose.sh down -v`，否则会删除独立 test 数据库卷。
