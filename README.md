# 三环境部署包

这是 2026-11-27 正在运行的版本，Git 提交 `e15cd577fd76d594b4bb741e2d8aa128f2dec9c8`，三套环境的 `APP_VERSION` 都是这一版。来源仓库是 `YuanYuan152/WeChat-Appointment-Mini-Program` 的 `dev`。

包含：

- `WeChat-Appointment-Mini-Program/`：该提交的源码
- `bundles/wechat-appointment-dev.bundle`：同一提交的 Git 对象。部署脚本按这个 40 位 SHA 创建 `releases/<SHA>`，所以新机器必须用这个 bundle 恢复 Git，不能只拷贝源码目录
- `environments/{dev,test,production}/`：compose、Dockerfile、Nginx 片段和发版脚本
- `nginx/sites-available/`：现网 dev、test、production，以及中建企业站的反代配置
- 各环境的 `*.env.example`：保留端口、域名、镜像和目录，密钥写成 `CHANGE_ME`
- `EAP_project_site/zhongjian_site/`：广厦心安中建前端，提交 `f4695af221e43451f41725781d2ec597646786ef`
- `systemd/zhongjian-eap-site@.service`：local、dev、test、prod 四个实例的服务单元

不包含：数据库数据、上传文件、量表 JSON、微信支付证书，以及 `dev.env`、`test.env`、`production.env` 里的真实口令。目标仓库是公开的。

## 在新机器上部署

需要 Docker、Nginx，以及一块挂到 `/data` 的磁盘。把本仓库克隆到脚本写死的路径：

```bash
git clone https://github.com/MichaelHRQDSG/deployment_for_tj.git /data/mini_program
cd /data/mini_program
./bootstrap-host.sh
```

`bootstrap-host.sh` 会从 bundle 检出上述 SHA，并建立 `/data/mini_program/releases/<SHA>`。如果对应的 env 文件还不存在，会从 example 复制一份并设为 `0600`。

然后：

1. 编辑三个 env，替换全部 `CHANGE_ME`。
2. 把微信支付证书放到 env 里 `WECHAT_PAY_*_PATH` 指向的位置。
3. 对三个 env 执行 `releases/<SHA>/deploy/scripts/prepare-data-dirs.sh --apply`，生成上传和量表目录。量表内容需要另外同步，空目录只能让服务把目录挂上。
4. 把 `nginx/sites-available` 的三个文件放进 `/etc/nginx/sites-available` 并启用，把 `nginx/snippets/wechat-biz-domain-verify.conf` 放进 `/etc/nginx/snippets`。证书申请完成后再重载 Nginx。
5. 按环境启动。日常不要执行 `docker compose down -v`。

```bash
cd /data/mini_program/environments/dev
./dev-compose.sh up -d mssql
./dev-compose.sh --profile database-init run --rm --no-deps migrate
./dev-compose.sh up -d --build --no-deps --wait backend admin eap
```

test 用 `environments/test/test-compose.sh`。production 用 `environments/production/production-compose.sh`，空库第一次用 `bootstrap-production-db.sh`。

从 dev 升到 test、再升到 production 时，用 `environments/test/promote-from-dev.sh` 和 `environments/production/promote-from-test.sh`。它们使用同一个 SHA，并按各自域名重新构建前端镜像。

## 中建企业站

源码在 `EAP_project_site/zhongjian_site`。四个环境的地址和端口在 `config/corp-env/.env.{local,dev,test,prod}`，里面没有口令。`node_modules` 和 `.next-*` 不在仓库里，需要在新机器上安装依赖并构建。

systemd 使用 `/data/mini_program/runtime/node`。把 Node.js 22 装到这个路径，或改 `systemd/zhongjian-eap-site@.service` 里的 `PATH`。

```bash
cd /data/mini_program/EAP_project_site/zhongjian_site
npm ci
./scripts/corp-build.sh all
sudo cp /data/mini_program/systemd/zhongjian-eap-site@.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now zhongjian-eap-site@local zhongjian-eap-site@dev zhongjian-eap-site@test zhongjian-eap-site@prod
```

再启用 `nginx/sites-available/zhongjiansanju-eap`。只拉代码、不执行 `corp-build.sh`，页面不会更新。
