# RAX3000M-NAND 实机调研档案与 Kwrt 25.12 云编译架构笔记

本文档完整记录针对 `192.168.10.1`（`CMCC RAX3000M NAND`）的实机摸排数据、技术调研结论、方案选型依据以及云编译排障记录，供后续迭代开发与跨会话查阅。

---

## 一、实机硬件与基础系统基线（2026-12-26 采集）

| 项目 | 实机参数 | 说明 |
| :--- | :--- | :--- |
| 设备型号 | `CMCC RAX3000M (NAND version)` | MT7981B (双核 A53 1.3GHz) + MT7976CN (AX3000) |
| 设备树 `board_name` | `cmcc,rax3000m-nand` | 对应 Kwrt `mt7981b-cmcc-rax3000m-nand.dts` |
| 固件与内核基线 | `Kwrt 25.12-SNAPSHOT` / `Linux 6.12.115` | `aarch64_cortex-a53`，包管理器为 **`opkg`** (`CONFIG_USE_APK=n`) |
| 内存与临时盘 | 总内存 ~512MB (`tmpfs /tmp` 上限 `241.8 MB`) | 已启用 `zram-swap` |
| 机身 NAND 闪存布局 | `mtd4: 07200000 "ubi"` (114 MiB NMBM UBI) | `/rom` 占 `45.5 MB` (SquashFS)；可写 `/overlay` 总计 **`51.1 MB`** |
| 外接 USB 存储 | `/dev/sda1` -> `/mnt/sda1` (`14.3 GB` `ext4`) | 运行在 **USB 2.0 (`480 Mbps`)** 总线，无 USB 3.0 2.4GHz 射频干扰 |
| 管理后台 IP | `192.168.10.1/24` (`br-lan`) | 已关闭 LAN DHCPv6 / RA / NDP 及 `wan6.auto` |

---

## 二、编译空间测算结论（为何采用云端编译）

1. **完整源码编译空间需求**：
   - 源码 + Feeds (`3~5 GB`) + `dl/` 下载包 (`5~10 GB`) + `staging_dir/` 交叉工具链 (`8~15 GB`) + 基础 `build_dir/` (`25~35 GB`) + **Go (`xray-core`) & Rust 1.96/LLVM (`smartdns-ui`, `shadowsocks-rust`) 重型构建增量 (`+20~35 GB`)**。
   - GitHub Actions 实测（单机型 `cmcc_rax3000m-nand` 完整编译）：清理 Runner 无用预装环境后总盘 `145 GB`，编译完成时总占用约 **`82 GB`（剩余 `63 GB`）**，其中工具链 + Host Rust 缓存压缩包约 **`400 MB`**。
2. **本机 WSL2 评估**：
   - 虽然 WSL2 内 `df -h` 显示虚拟盘上限 `952 GB`，但宿主 Windows 系统盘物理剩余约 `121 GB`，且本机 `20 线程 + 15GiB RAM` 全速跑 Rust/LLVM 易触发 OOM。
   - 采用 **本地只放 `1.5 MB` 定制仓库 + GitHub Actions 免费云编译** 彻底解决了本地磁盘占用与海外源码拉取问题。

---

## 三、`/mnt/sda1` 依赖调研与「方案一」设计细节

### 1. 实机 `/mnt/sda1` 原始状态（共占 `147.7 MB`）
- `/mnt/sda1/xray/xray` (`33.9 MB`)：实机旧配置指向的 Xray 核心（`v26.9.30`），而机身 `/rom/usr/bin/xray` 实际已内置更新的 `v26.10.31`（未压缩 `28.4 MB`），存在重复且版本倒挂。
- `/mnt/sda1/xray/rules/` (`29.5 MB`)：存放每周日 `06:00` 自动更新的 `Loyalsoldier` 版 `geoip.dat` (`15.9M`) 与 `geosite.dat` (`11.3M`)。因在线下载替换峰值需 `40~50 MB` 可写空间，不宜放入仅有 `51.1 MB` 的机身 `/overlay`。
- `/mnt/sda1/logs/smartdns/` (`79.4 MB`)：存放 `smartdns-ui` 30 天查询历史 SQLite 数据库 `smartdns.db` (`45.4M` + `4.0M` WAL) 及轮转日志。高频写库且体积超过 `/overlay` 容量，必须留在外接盘（或无盘时退回 `/tmp`）。
- 其余目录（`lan-migration-*`、`preupgrade-20261108`、`pw-diagnostic-*`、`smartdns-setup-*` 共 `~4.9 MB`）：均为历史备份归档，无运行依赖。

### 2. 实机 DNS 与分流链路（已备份固化至 `custom/files/`）
```text
局域网终端 (:53)
  -> PassWall2 dnsmasq (:2004)
  -> Xray DNS 分流 (:2002)
  -> 国内直连 helper (:2003)
  -> SmartDNS (:6053, 仅监听 br-lan 与 lo, auto_set_dnsmasq=0)
  -> 并发查询 AliDNS (223.5.5.5 / 223.6.6.6) + WAN DHCP DNS (由 95-smartdns-wan 动态同步至 wan-upstreams.conf)
```
- **防写爆保护机制 (`storage-guard`)**：OpenWrt 开机顺序为 `S11fstab` -> `S19smartdns` -> `S99passwall2`，而 USB 块设备枚举是异步的。新增 `S18storage-guard` 与 `hotplug.d/block/99-storage-guard` 后，只要 `/mnt/sda1` 未出现在 `/proc/mounts` 中，就自动将 SmartDNS 日志/UI 库切到 `/tmp/smartdns-fallback`、将规则库切回 `/rom` 内置的 `/usr/share/v2ray/`，绝不写入 `/overlay/upper/mnt/sda1`。

---

## 四、硬件加速与无线驱动/配置调研结论

### 1. MT7981 硬件加速（PPE HNAT + WED）与 PassWall2 的协同原理
- 实机已开启 `TurboACC`（`flow_offloading='1'`, `flow_offloading_hw='1'`, `fullcone='2'`, `tcpcca='bbr'`）及 `mt7915e` 模块参数 `wed_enable=Y`；`fw4` 的 `flowtable ft` 绑定了 `{ eth1, lan1, lan2, lan3, phy0-ap0, phy1-ap0 }` 并开启 `flags offload`。
- **零冲突原因**：PassWall2 开启了 `enable_geoview_ip='1'`，在 `nftables` `prerouting` 阶段将中国大陆 IP 集 (`@psw2_*_CN`) 直接 `return`，这部分直连流量随后经过 `fw4 forward` 链命中 `flow add @ft` 进入 **PPE + WED 硬件直通加速**；而海外代理与 FakeIP (`198.18.0.0/16`) 流量在 `prerouting` 阶段被 `tproxy ip to :2001` 送入本机 Xray 套接字（走 `INPUT -> Xray -> OUTPUT`），不经过 `forward` 链，因此不会被硬加速抢流或泄漏。
- **双核硬中断优化**：实机默认 `15100000.ethernet`、`mt7915e`、`xhci-hcd` 全部绑在 `CPU0`（`CPU1` 硬中断为 0）。编译工程已加入 `irq-affinity-mt7981` 将无线与 USB 硬中断迁移至 `CPU1`。
- **内核加密引擎 (`safexcel`)**：MT7981 的 `10320000.crypto` (EIP-97) 实机运行一天后 4 个队列中断全为 `0`，Xray 与 OpenSSL 均直接使用 ARMv8 CE 指令集；编译配置已移除无用的 `eip197-mini-firmware` 与 `kmod-crypto-hw-safexcel`。

### 2. 无线驱动与实机待切换优化项
- **驱动现状**：Linux `6.12` 下使用开源 `mt76` (`kmod-mt7915e`, backports `6.18.55` + `mt7981-wo-firmware`)，不适用旧版 `5.4`/`6.6` 闭源 `mt_wifi`。编译工程已将 `wpad-basic-mbedtls` 升级为完整版 `wpad-mbedtls`（支持 `802.11k/v/r`）。
- **实机当前尚未手动修改的配置项（备忘）**：
  为不影响当前在线网络，以下实机运行时配置尚未直接通过 SSH 修改（新编译固件在全新刷机时已默认生效；若选择**保留配置升级**，可在升级后按需在 LuCI 或 SSH 调整）：
  1. **实机 5GHz (`radio1`) 频宽**：实机当前仍为 `htmode='HE80'`、`channel='auto'`（握手上限 1201Mbps）。Kwrt 的 `CN` `wireless-regdb` 已移除 `5150-5350 @ 160` 的 `DFS` 限制，可随时在实机改为 `channel='36'` + `htmode='HE160'` 解锁 2402Mbps 满血速率：
     ```sh
     uci set wireless.radio1.channel='36'
     uci set wireless.radio1.htmode='HE160'
     uci commit wireless && wifi reload
     ```
  2. **实机 2.4GHz (`radio0`) IoT 稳定性**：实机当前为 `HE40` + `psk-mixed`，可按需改为 `htmode='HE20'` + 固定信道 (`1`/`6`/`11`) + `encryption='psk2+ccmp'`。
  3. **保留配置升级后的新服务启用**：`zzzz-custom-defaults` 在保留配置升级时也会自动运行一次（会将 `storage-guard` 与 `irq-affinity` 设为开机自启，并将 `passwall2` 的 `xray_file` 修正为 `/usr/bin/xray`），升级后可执行 `rm -f /mnt/sda1/xray/xray` 清理 U 盘上 33.9MB 的旧版 Xray 二进制。

---

## 五、云编译历史与排障记录

1. **Run #2 (`51834061642`, `package` 模式 `hello-kwrt`)**：47 分钟首次跑通全套补丁、交叉工具链编译与 `.ipk` 打包。发现 OpenWrt 25.12 工具链标记文件带哈希后缀导致缓存未触发保存，已在提交 `913a9d2` 改为检测 `*-openwrt-linux-*gcc` 并使用 `--filter=blob:none` 克隆修复。
2. **Run #4 (`51898533474`, `firmware` 模式首次全量编译)**：成功编完工具链、Linux 6.12 内核、Xray、Rust 1.96/LLVM 与 `libsmartdns_ui.so` 并成功上传了 **400 MB 工具链缓存**，最后在 `smartdns-webui` 前端构建报 `npm not found`（因磁盘清理误删了 `/usr/local/lib/node_modules`，而全量编完实际仍剩 63GB 磁盘空间）。已在提交 `5cbdd21` 保留宿主机 `npm` 并重跑 **Run #5 (`51931741915`)**。
