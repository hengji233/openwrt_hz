# AGENTS.md — 项目上下文与开发维护准则

本文件会在每次新对话进入 `/home/zhao/openwrt` 工作区时自动加载，用于保持跨对话上下文一致性。更完整的实机调研数据与架构推导见 [docs/ARCHITECTURE_AND_NOTES.md](docs/ARCHITECTURE_AND_NOTES.md)。

---

## 1. 环境与仓库概览

- **本地环境**：WSL2 (`ext4` 分区，20 线程 CPU / 15GiB RAM / 4GiB Swap)。注意宿主 Windows 系统盘物理剩余空间约 120GB，**不要在本地直接跑完整 OpenWrt 源码编译**，统一采用 **「本地维护定制层 (`custom/`) + GitHub Actions 云端编译 + 本地 SSH 联调部署」** 工作流。
- **GitHub 云编译仓库**：`https://github.com/hengji233/openwrt_hz`（**Public 公开仓库**，`main` 分支；本地 Git 已绑定 Windows `ucrt64/bin/git-credential-manager.exe`）。
- **安全红线**：由于远端为公开仓库，**严禁向 Git 跟踪文件中写入路由器 SSH 密码、私钥、Wi-Fi 密码或代理订阅/节点敏感配置**（本地临时配置须放入 `.env.local` 并确保被 `.gitignore` 忽略）。
- **目标路由器**：`192.168.10.1`（用户 `root`，包管理器为 `opkg` / `.ipk`，上游基线为 `Kwrt 25.12-SNAPSHOT` / `openwrt-25.12` / Linux `6.12`）。

### 当前进度（2026-12-27）

- `test/xray-official-release` 分支的 [Actions #9](https://github.com/hengji233/openwrt_hz/actions/runs/51967609083) 全量构建通过，约 54.7 MiB 的 `sysupgrade.bin` 已保留配置刷入实机。已确认 PassWall2 启用、`/usr/bin/xray` 运行 XTLS 官方 `26.12.22`、SmartDNS 运行；尚未验证代理节点实际出网。
- #9 固件漏打包 Web 服务，导致升级后一度无法打开 LuCI。已在实机补装 `uhttpd`、`uhttpd-mod-ubus` 和 `luci-mod-admin-full`，沿用原 LAN HTTPS 证书，验证 `https://192.168.10.1/` 能登录并打开概览。仓库已有 LuCI 打包修复和 manifest 检查，记录时尚未推送或重编。
- Actions 已在本地工作流中配置独立的 C/C++ 和 Rust 编译缓存，前者目标上限 768 MiB、后者 1.5 GiB，尚未推送或经过云端编译验证。#9 命中交叉工具链缓存，编译仍耗时约 3 小时 24 分钟；测量方法与时间基线见[架构笔记第六节](docs/ARCHITECTURE_AND_NOTES.md#六actions-缓存分析)。
- 暂不编译新固件。以后若经常只改默认配置、覆盖文件或预装包，优先评估[用同批 ImageBuilder 与 `.ipk` 快速组装](docs/ARCHITECTURE_AND_NOTES.md#七复用已编译包快速组装固件待验证)，比给全量 `make world` 启用更多缓存更直接。

---

## 2. 硬件与闪存分区强约束（防变砖必读）

- **机型**：`CMCC RAX3000M (NAND version)`（MediaTek MT7981B 双核 Cortex-A53 + MT7976CN Wi-Fi 6，512MB RAM）
- **平台与设备标识**：`mediatek/filogic` (`aarch64_cortex-a53`)，`board_name` 必须为 **`cmcc,rax3000m-nand`**（由 `devices/mediatek_filogic/patches/01-360t7.patch` 与 `mt7981b-cmcc-rax3000m-nand.dts` 定义，而非 OpenWrt 官方合并版的 `cmcc,rax3000m`）。
- **实机 `/proc/mtd` 分区表（114MB NMBM UBI 布局，`KERNEL_IN_UBI := 1`）**：
  - `mtd0`: `00100000` `"bl2"`
  - `mtd1`: `00080000` `"u-boot-env"`
  - `mtd2`: `00200000` `"factory"`
  - `mtd3`: `00200000` `"fip"`
  - `mtd4`: `07200000` `"ubi"`（`IMAGE_SIZE := 116736k`；实机 `/rom` 约 45.5MB SquashFS，可写 `/overlay` 约 51.1MB）
- 升级固件优先使用 `scripts/sysupgrade-router.sh`，其会自动核验 `cmcc,rax3000m-nand`、`07200000` UBI 分区及 `sysupgrade -T` 镜像元数据。

---

## 3. 已落地的核心架构决策

### 3.1 存储与 `/mnt/sda1` 外接盘策略（方案一：程序归 ROM + 动态数据留 U 盘 + 拔盘防写爆兜底）
- **背景**：路由器插有一块 14.3GB `ext4` U 盘（挂载于 `/mnt/sda1`，工作在 USB 2.0 `480Mbps` 模式，无 USB 3.0 的 2.4GHz 射频干扰）。机身可写 `/overlay` 仅 `51.1MB`，装不下 `smartdns-ui` 的 `smartdns.db`（~50MB+ 且高频写 SQLite WAL）及在线更新解压时的完整规则集峰值。
- **工程实现**：
  1. **Xray 二进制归机身 ROM**：`custom/packages/xray-core/Makefile` 固定版本和 SHA-256，将 XTLS 官方 ARM64 二进制打包到 `/rom/usr/bin/xray`，供 PassWall2 走 `/usr/bin/xray`；用户不需要 AnyTLS，无需保留 `kiddin9` 的第三方 AnyTLS 补丁。
  2. **ROM 内置最新规则兜底基线**：`custom/diy.sh` 在云编译时自动拉取最新 `Loyalsoldier/v2ray-rules-dat` (`geoip.dat` + `geosite.dat`) 打入 `/rom/usr/share/v2ray/`。
  3. **防写爆 NAND 守护 (`storage-guard`)**：`custom/files/usr/libexec/storage-guard` 配合 `S18storage-guard`（在 `S11fstab` 之后、`S19smartdns` 之前运行）与 `etc/hotplug.d/block/99-storage-guard`：
     - 当 `/mnt/sda1` 已真实挂载时：SmartDNS 日志与 `ui_data_dir` 指向 `/mnt/sda1/logs/smartdns`，PassWall2 规则指向 `/mnt/sda1/xray/rules/`；
     - 当未插 U 盘或开机 USB 异步枚举尚未完成时：自动回退到 `/tmp/smartdns-fallback`（内存盘）与 `/usr/share/v2ray/`（ROM），**严防向未挂载的 `/mnt/sda1` 目录写数据导致撑爆 51MB NAND `/overlay`**。
  4. **SmartDNS + PassWall2 联动固化**：已将实机调优的 `usr/libexec/smartdns-wan-upstreams`、`etc/hotplug.d/iface/95-smartdns-wan` 与 `etc/smartdns/custom.conf`（6053 端口、同步 WAN DHCP DNS、短视频/微信 CDN 禁过期缓存、Apple Push 禁 IPv6）固化进 `custom/files/`。

### 3.2 硬件加速与双核 CPU 中断分流
- **PPE HNAT + 无线 WED 与 PassWall2 协同**：
  - 保持 `TurboACC` 开启 `nftables` `flow_offloading_hw='1'` + `mt7915e wed_enable=Y` + `fullcone='2'` + `tcp_bbr`（不使用旧版第三方 SFE）。
  - PassWall2 开启 `geoview` 内核集前置分流：中国大陆 IP 在 `prerouting` 链直接 `return` 后进入 `fw4 forward -> flow add @ft`，享受 MT7981 硬件 PPE + WED 千兆直通加速；代理与 FakeIP (`198.18.0.0/16`) 流量在 `prerouting` 阶段被 `TPROXY` 劫持入本机 `:2001` 套接字（不经过 `forward` 链），与硬加速完全无冲突、零泄漏。
- **精简无用内核加密模块**：MT7981 的 `kmod-crypto-hw-safexcel` (EIP-97) 实机中断为 0（Xray/OpenSSL 走 Cortex-A53 ARMv8 CE 硬件指令集），且 `eip197-mini-firmware` 仅供 MT7986/MT7988 使用，已在 `custom/rax3000m-nand.config` 中设为 `=n`。
- **双核硬中断分核 (`irq-affinity-mt7981`)**：解决默认所有硬中断 100% 挤在 `CPU0` 的瓶颈，开机 (`S97irq-affinity`) 及网卡热插拔 (`99-irq-affinity`) 自动将有线 `15100000.ethernet` 绑在 `CPU0` (`0x1`)，将无线 `mt7915e` 与 USB `xhci-hcd` 分流到 `CPU1` (`0x2`)。

### 3.3 无线驱动与配置策略
- **驱动路线**：Linux `6.12` (`openwrt-25.12`) 仅适用开源 `mt76` (`kmod-mt7915e` + `mt7981-wo-firmware`，Kwrt 集成 `6.18.x` backports)，不适用停留在旧内核的闭源 `mt_wifi`。
- **漫游升级**：`custom/rax3000m-nand.config` 已用完整版 `wpad-mbedtls` 替换 `wpad-basic-mbedtls`，解锁 `802.11k/v/r` 漫游支持。
- **频宽与信道**：Kwrt 已打 `wireless-regdb` 补丁，`CN` 国家码下 `(5150 - 5350 @ 160)` 已移除 `DFS` 雷达检测标记。`zzzz-custom-defaults` 在全新刷机时默认设 5GHz 为 `channel 36` + `HE160`（2402Mbps 满血）、2.4GHz 为 `HE20`（保留配置升级时不覆盖用户既有无线设置）。

---

## 4. GitHub Actions 云编译维护注意事项

- **工作流文件**：[.github/workflows/build-rax3000m.yml](.github/workflows/build-rax3000m.yml)
- **触发机制**：
  - 手动触发 (`workflow_dispatch`)：可选 `firmware`（完整固件并自动发 Release）或 `package`（仅极速编译指定 `.ipk` 单包）以及 `ssh_debug`（Upterm 远程进编译机排错）。
  - 推送触发 (`push`)：**仅当 commit message 包含 `[build]` 时才自动触发编译**；普通代码/文档提交直接 `git push` 不会触发编译。
- **已验证的构建避坑规则**：
  1. **严禁在清理 Runner 磁盘时删除 `/usr/local/lib/node_modules` 或宿主机 `npm`**：`kiddin9/op-packages` 中的 `smartdns/Makefile` 构建 `smartdns-ui` 前端时直接调用宿主机 `npm`（即使保留，全量编译完磁盘仍剩 ~63GB）。
  2. **保持单机型配置**：`custom/rax3000m-nand.config` 显式关闭了上游 `devices/common/.config` 中的 `CONFIG_TARGET_ALL_PROFILES`、`CONFIG_ALL_NONSHARED` 和 `CONFIG_IB`，切勿随意恢复，否则编译时间和空间占用会翻倍。
  3. **保持工具链缓存兼容**：克隆 `openwrt` 源码需保留 `--filter=blob:none`（不可改回 `--depth 1`，否则 `stupidloud/cachewrtbuild` 无法通过 `git log -n1 tools toolchain` 计算缓存 Key）。现有缓存包括 `staging_dir/host*` 与 `staging_dir/tool*`；仅命中此缓存不会跳过 `rust/host`，也不跨运行保存 `.ccache`。
