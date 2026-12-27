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
    - GitHub Actions 实测（单机型 `cmcc_rax3000m-nand` 完整编译）：清理 Runner 无用预装环境后总盘 `145 GB`，编译完成时总占用约 **`82 GB`（剩余 `63 GB`）**，现有工具链缓存压缩包约 **`400 MiB`**。#9 命中缓存后仍重建 Host Rust。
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
   3. **保留配置升级后的新服务启用**：`zzzz-custom-defaults` 在保留配置升级时也会自动运行一次（会将 `storage-guard` 与 `irq-affinity` 设为开机自启，并将 `passwall2` 的 `xray_file` 修正为 `/usr/bin/xray`）。#9 刷入后已确认 Xray 进程实际运行 `/usr/bin/xray`；旧 U 盘二进制未在本次操作中清理。

---

## 五、云编译历史与排障记录

1. **Run #2 (`51834061642`, `package` 模式 `hello-kwrt`)**：47 分钟首次跑通全套补丁、交叉工具链编译与 `.ipk` 打包。发现 OpenWrt 25.12 工具链标记文件带哈希后缀导致缓存未触发保存，已在提交 `913a9d2` 改为检测 `*-openwrt-linux-*gcc` 并使用 `--filter=blob:none` 克隆修复。
2. **Run #4 (`51898533474`，首次全量编译)**：并行阶段已记录 `xray-core failed to build`，单线程重试又在 `smartdns-webui` 遇到 `npm not found`；本次仍保存了约 **400 MiB 工具链缓存**。原因是磁盘清理误删了 `/usr/local/lib/node_modules`。提交 `5cbdd21` 保留宿主机 `npm` 后重跑了 **Run #5 (`51931741915`)**。
3. **Run #5 / #7：定位 Xray 源码包失败**。#5 在 `xray-core` 首次报错约 59 分钟后手动取消，#7 单包详细日志确认：`kiddin9` 的 `110-add-anytls-proxy.patch` 无法对 Xray `v26.12.22` 的 `main/distro/all/all.go` 打补丁。用户不使用 AnyTLS；改为携带官方 ARM64 二进制的同名本地包，PassWall2 明确选择 `Basic_Core_Xray`（ARM64 原默认会同时选 Xray、sing-box）。
4. **Run [#8](https://github.com/hengji233/openwrt_hz/actions/runs/51966274558) / [#9](https://github.com/hengji233/openwrt_hz/actions/runs/51967609083)：单包、全量固件和实机升级验证通过**。分支 `test/xray-official-release`，构建提交 `7a07873`。#8 `.ipk` 内二进制与官方 Release 逐字节一致。#9 的 `sysupgrade.bin` 为 `57,395,473` 字节，SHA-256 为 `8a0098bec47b96c4628a285e5944a9a12d18d504bd5de246d623ef0e18a1294b`；核验实机 `cmcc,rax3000m-nand`、`07200000` UBI、上传副本 SHA-256 和 `sysupgrade -T` 后保留配置刷入。重启后确认 PassWall2 `26.12.1-r219`、Xray `26.12.22-r1`、SmartDNS `48.5-r16`；本机 DNS 查询正常，尚未验证代理节点实际出网。升级前配置包仅保存在本机受限的临时目录，不纳入仓库。
5. **#9 LuCI 回归**：升级后 SSH 正常，但端口 80、443 拒绝连接。manifest 有 `luci-base`，却没有 Web 服务；`make defconfig` 日志中 `luci-nginx` 与 `nginx-ssl` 存在循环依赖。实机通过现有 Kwrt feed 补装 `uhttpd`、`uhttpd-mod-ubus`、`luci-mod-admin-full`，监听 LAN 的 `192.168.10.1:80/443`、沿用旧 LAN HTTPS 证书，已验证 HTTPS 登录和概览 HTTP 200。下一版配置改用 `luci-light` + `uhttpd`；Actions 在打包上传前检查这三个包是否进入设备 manifest。此修复记录时仍在本地，未推送、未重编。

---

## 六、Actions 缓存分析

#9 使用 5 个编译线程，Job **3 小时 32 分钟**、其中 `Compile (firmware)` **3 小时 23 分 50 秒**。工具链缓存约 **400 MiB**，恢复约 **6 秒**；`make download` **1 分 42 秒**。`target/linux compile` 到 `package/compile` 约 **19 分钟**；`rust host-compile` 启动到依赖 Rust 的 SmartDNS UI / Shadowsocks Rust 开始编译，间隔约 **2 小时 47 分钟**，期间其他包并行，所以该间隔不能直接当作 Rust 独占耗时。

| 优先级 | 建议缓存 | 依据和边界 |
| --- | --- | --- |
| 保留 | `staging_dir/host*`、`staging_dir/tool*` | 现有工具链缓存命中有效，仅需继续保持独立。`rust/host` 的构建标记在 `build_dir`，安装步骤还写入目标 `staging_dir/.../host`，所以该缓存不能完整复用 Rust 主机工具链。 |
| 第一优先 | 单独测 `openwrt/.sccache`；评估 Rust 主机工具链成品 | 上游支持 `CONFIG_RUST_SCCACHE`，#9 未启用。先对同源码和配置跑冷、热两轮，记录 `sccache --show-stats` 和 Rust 阶段时间；不能假定 Rust bootstrap 和 LLVM 都会命中。若 Host Rust 仍占大头，再单独产出并复用匹配 Runner、目标 libc/架构、Rust 配方及补丁的已构建工具链，不靠伪造构建标记跳过编译。 |
| 第二优先 | `openwrt/.ccache` | #9 的 `CONFIG_CCACHE=y` 已生效，但 Actions 没有跨运行保存它。单独持久化 C/C++ 缓存，收集 `ccache -s`，对比内核阶段，不和工具链缓存一起滚动。不替代链接或镜像打包。 |
| 暂缓 | 下载缓存：`openwrt/dl`、Cargo registry/git、npm 下载缓存 | #9 的源码下载只用约 102 秒。若日志显示依赖下载变慢，再分开缓存包下载；Cargo 默认 `CARGO_HOME=$(DL_DIR)/cargo`，缓存下载文件即可，避免顺带缓存 `bin`、认证信息或任意配置。 |

实验应尽量固定 OpenWrt 和 feeds 的 commit、Runner 镜像、固件配置及并行度；缓存 key 区分目标和编译器，按类型设大小上限并记录恢复/保存时间。GitHub 缓存不会原地更新，暖缓存需要带滚动 key 和稳定恢复前缀；测试分支新写的缓存也不会自动供 `main` 读取。不要整体缓存 `build_dir`、交叉目标目录或刷机镜像；镜像继续走 Actions Artifacts。若确认不需要 SmartDNS UI 和 Shadowsocks Rust 客户端，可以另做裁剪实验并检查最终依赖是否仍拉入 Rust。

### 现有 Actions 的编译缓存（已配置，待云端验证）

保留现有 `firmware`、`package` 两条构建路径，无需引入 ImageBuilder。[`build-rax3000m.yml`](../.github/workflows/build-rax3000m.yml) 用独立的 `actions/cache/restore` 恢复 `openwrt/.ccache` 和 `openwrt/.sccache`，仅完整固件编译成功后用 `actions/cache/save` 保存新快照；`clean_cache` 跳过远端缓存的读取和更新，不删除已有缓存。现有 `cachewrtbuild` 继续只负责交叉工具链，避免重复缓存。

- **C/C++**：沿用 `CONFIG_CCACHE=y`，`.ccache` 目标上限 **768 MiB**，编译前清零统计、结束后输出 `ccache -s`。
- **Rust**：安装 `sccache`，在 CI 的最终配置启用 `CONFIG_RUST_SCCACHE=y`，`.sccache` 目标上限 **1.5 GiB**，编译后输出 `sccache --show-stats`。单独比较 `rust/host` 的耗时；若 LLVM 或 bootstrap 几乎没有命中，再评估单独复用 Host Rust 成品。
- **缓存键与容量**：按缓存类型、Runner 系统/架构、目标与工具链指纹区分，Rust 另含配方版本。用周编号生成不可变快照，上一周的快照可按稳定前缀恢复；同一分支、同一 key 每周最多保存一份。两类缓存共占 Runner 约 **2.25 GiB** 的目标上限（另有归档开销），上传后计入 GitHub Actions 仓库缓存额度，不计入 Git 或固件。先跑冷构建生成缓存，再跑同配置热构建验证净收益。

---

## 七、复用已编译包快速组装固件（待验证）

这是只改首次启动配置、`custom/files/` 或预装包列表时的另一个选项，不是给当前 Actions 加缓存的前置步骤。它可以复用已编译的软件包，跳过 SmartDNS UI、Shadowsocks Rust 等未改动包的源码编译；单纯把旧 `.ipk` 缓存在 `bin/packages` 不会让现有 `make world` 自动跳过编译。

1. **产出一次可复用的底座**：在单机型 `cmcc,rax3000m-nand` 全量构建中试开 `CONFIG_IB`（当前关闭），保持 `CONFIG_TARGET_ALL_PROFILES`、`CONFIG_ALL_NONSHARED` 关闭。保存同一次构建产生的 ImageBuilder、目标和通用 `.ipk` 仓库及其索引（含定制包和依赖）。记录 OpenWrt/feeds commit、定制提交、最终配置和校验和，用同一版本标识关联这些产物。
2. **按改动选择构建路径**：配置或预装包列表变化时，用同批 ImageBuilder 组装；只修改单个包时，用匹配的 SDK 或原始构建环境编出 `.ipk`，更新仓库索引后组装。内核、设备补丁、工具链或 feeds 基线变化时，重建底座。`kmod` 的内核 ABI 必须完全匹配，不能只看 `aarch64_cortex-a53` 是否相同。
3. **首轮验证**：用同一底座重做一份未改配置的镜像，对比设备 manifest、LuCI 所需包、PassWall2/Xray 版本和规则文件，再检查 `supported_devices`、镜像体积、SHA-256 和实机 `sysupgrade -T`。`custom/diy.sh` 里改源码或下载规则的部分不等于 ImageBuilder 的覆盖文件步骤；快速组装前要确认 LAN 默认配置、ROM 规则和自定义启动脚本都已纳入底座或明确传入，而不是漏掉。

### 对当前仓库的具体改动点

- **底座产物**：给现有 `firmware` 模式加默认关闭的 `export_imagebuilder` 开关，只在手动导出时启用 `CONFIG_IB=y` 和 `CONFIG_IB_STANDALONE=y`，不改现有固件路径的默认行为。独立归档 ImageBuilder、最终 manifest、用于 `PACKAGES` 的基准包名列表、实际 `files/` 覆盖目录、版本记录和校验和。单机型底座只含那次构建出的包；后续新加且未编过的包仍需单编。
- **先处理 Kwrt 的 ImageBuilder 补丁**：[`devices/common/patches/imagebuilder.patch`](../devices/common/patches/imagebuilder.patch) 会把 opkg 仓库重写为 `file:///www/wwwroot/dl.openwrt.ai/...`（Kwrt 构建服务器目录），还用 `|| true` 忽略软件包安装失败。导出模式应只使用同批的本地包仓库，并让必要包安装失败直接中断；不要沿用该服务器路径，也不要从滚动线上 feed 补包。
- **快速组装工作流**：另建手动工作流，输入明确的底座 run ID，下载并校验底座；对照基准包列表生成 `PACKAGES`，将当前覆盖文件合并到归档的 `files/`，再用 `make info` 确认 profile、`make manifest` 对比包清单，最后 `make image PROFILE=cmcc_rax3000m-nand PACKAGES="…" FILES="…" BIN_DIR="…"`。复用正常固件的 LuCI manifest 检查，并确认包版本或 ABI 不符时任务失败。预装包列表不要直接从 ImageBuilder 默认值推断：其中可能不含定制固件里选中的所有包。

这条路径目前只记录方案，未修改 Actions 触发方式、未启用 `CONFIG_IB`，也未生成或部署新镜像。
