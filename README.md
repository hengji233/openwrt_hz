# Kwrt 25.12 云端编译与本地联调工程 (`CMCC RAX3000M NAND`)

本工程针对 **`CMCC RAX3000M (NAND version)`**（`cmcc,rax3000m-nand`，`mediatek/filogic`，114MB NMBM UBI 分区布局）搭建，采用 **「本地维护代码与配置 + GitHub Actions 云端编译 + 本地 SSH 联调部署」** 工作流，本地占用不到 10 MB 磁盘空间。

> **跨会话记忆与完整调研档案**：
> - [AGENTS.md](AGENTS.md)：AI 助手跨对话自动加载的硬件约束、存储/加速架构准则与云编译避坑规范。
> - [docs/ARCHITECTURE_AND_NOTES.md](docs/ARCHITECTURE_AND_NOTES.md)：`192.168.10.1` 实机摸排数据、`/mnt/sda1` 方案一设计、MT7981 硬加速/双核中断/无线调优结论及实机待切换项清单。

---

## 一、目录结构

```text
.
├── .github/workflows/
│   └── build-rax3000m.yml             # GitHub Actions 云编译流水线（支持完整固件 & 单包 .ipk 极速编译）
├── custom/                            # 【日常修改区】你的专属定制层（与上游解耦）
│   ├── rax3000m-nand.config           # 机型与插件编译配置（单机型加速编译 + wpad-mbedtls 完整漫游支持）
│   ├── diy.sh                         # 编译前脚本（内置最新 Loyalsoldier 规则、注入自定义包/补丁/文件）
│   ├── files/                         # 打包进固件根目录 / 的覆盖文件
│   │   ├── etc/uci-defaults/zzzz-custom-defaults  # 首次启动默认初始化（LAN IP、WED、5G HE160 等）
│   │   ├── etc/init.d/{storage-guard,irq-affinity}# U盘拔盘防写爆守护 & MT7981 双核硬中断分流服务
│   │   ├── etc/hotplug.d/...                      # WAN DHCP DNS 同步、USB 热插拔与网卡中断绑定钩子
│   │   ├── etc/smartdns/custom.conf               # SmartDNS 精细缓存与 Apple Push 规则
│   │   └── usr/libexec/...                        # storage-guard / smartdns-wan-upstreams / irq-affinity
│   ├── packages/                      # 你自研或二次修改的软件包目录（含 hello-kwrt 示例模板）
│   ├── patches/                       # 自定义 OpenWrt 源码或内核补丁（放入 *.patch 自动生效）
│   └── snapshots/
│       └── router-installed-packages.txt # 192.168.10.1 路由器的 351 个已安装包基线快照
├── devices/                           # 上游 Kwrt (25.12) 的 common 与 mediatek_filogic 基础补丁/DTS
│   ├── common/
│   └── mediatek_filogic/
└── scripts/                           # 本地与路由器 (192.168.10.1) SSH 联调脚本
    ├── setup-ssh-key.sh               # 一键配置路由器 SSH 免密公钥登录
    ├── deploy-ipk.sh                  # 一键上传并在路由器安装测试 .ipk 单包
    ├── sysupgrade-router.sh           # 校验 board_name、UBI 分区与镜像签名后安全刷机
    └── sync-router-packages.sh        # 同步路由器当前已安装插件列表到本地快照
```

---

## 二、快速上手流程

### 1. 配置路由器 SSH 免密登录（只需执行一次）
```bash
./scripts/setup-ssh-key.sh
```
按提示输入一次 `192.168.10.1` 的 `root` 密码后，后续所有脚本与 `ssh root@192.168.10.1` 均可免密操作。

### 2. 推送到你的 GitHub 仓库
在 GitHub 新建一个仓库（公开仓库 Actions 完全免费不限时长；私有仓库每月有 2000 分钟免费额度），然后在本地绑定并推送：
```bash
git remote add origin https://github.com/<你的用户名>/<你的仓库名>.git
git push -u origin main
```

### 3. 触发云端编译（两种方式）

- **方式 A：GitHub 网页手动触发（推荐，可灵活选模式）**
  打开 GitHub 仓库 -> **Actions** -> **Build Kwrt (CMCC RAX3000M NAND)** -> **Run workflow**：
  - `build_mode = firmware`：完整编译 `RAX3000M-NAND` 固件，完成后自动发布到 **Releases** 与 **Artifacts**。
  - `build_mode = package`：仅编译指定单包（如 `hello-kwrt` 或你修改的某个 `luci-app-*`），命中工具链缓存后约 **5~15 分钟**即可在 Artifacts 下载 `.ipk`。
  - `ssh_debug = true`：编译前开启 Upterm SSH 会话，可在 Actions 日志里复制 SSH 命令直接连进云端编译机终端调试。

- **方式 B：本地提交代码时自动触发**
  普通 `git push` **不会**自动跑编译（节省免费额度）；当提交说明中包含 `[build]` 时会自动触发完整固件云编译：
  ```bash
  git commit -am "feat: 新增自定义插件配置 [build]"
  git push
  ```

---

## 三、日常定制怎么改？

1. **增删预装插件**：编辑 `custom/rax3000m-nand.config`
   - `CONFIG_PACKAGE_包名=y`：直接内置进固件 ROM
   - `CONFIG_PACKAGE_包名=m`：只编译出 `.ipk` 安装包，不内置进固件
   - `CONFIG_PACKAGE_包名=n`：禁用该包
2. **修改首次开机默认设置（IP / Wi-Fi / 主题 / 防火墙）**：编辑 `custom/files/etc/uci-defaults/zzzz-custom-defaults`（或把配置文件按路由器路径放入 `custom/files/etc/config/`）。
3. **开发或修改自己的软件包**：
   - 在 `custom/packages/` 下新建包目录（可参考 `custom/packages/hello-kwrt/`），或把需要魔改的第三方包源码放进来；
   - 在 `custom/rax3000m-nand.config` 中加上 `CONFIG_PACKAGE_<你的包名>=m`（或 `=y`）；
   - 在 GitHub Actions 选择 `package` 模式填包名极速编出 `.ipk`。
4. **添加源码/内核补丁**：将标准 `git diff` / `-p1` 补丁保存为 `custom/patches/xxx.patch`，云端编译时会自动按文件名顺序打入 OpenWrt 源码树。

---

## 四、下载产物后与 `192.168.10.1` 联调

- **测试单个 `.ipk` 软件包**：
  ```bash
  ./scripts/deploy-ipk.sh downloads/hello-kwrt_1.0.0-r1_all.ipk
  ```
- **安全升级完整固件**（自动核验 `cmcc,rax3000m-nand` 与 `07200000` 114MB UBI 分区表及 `sysupgrade -T` 校验）：
  ```bash
  # 保留现有配置升级
  ./scripts/sysupgrade-router.sh downloads/kwrt-*-cmcc_rax3000m-nand-squashfs-sysupgrade.bin

  # 不保留配置（应用固件内置默认配置）
  ./scripts/sysupgrade-router.sh downloads/kwrt-*-cmcc_rax3000m-nand-squashfs-sysupgrade.bin --clean
  ```
