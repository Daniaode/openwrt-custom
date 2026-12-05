# 下次发版必须确认的改动

发版（打 tag / 传 release 资产）前逐条核对，全部勾上再发。

## 本版（2026-12-05，负载与转发优化）—— 已发布 v25-20261205

已发布：<https://github.com/Daniaode/openwrt-x86/releases/tag/v25-20261205>
镜像 `ext4-combined.img.gz` sha256 `aba4cba5798574227155424fae8558310eb2a6b0fe26a8d2e3b27a8f3dc08613`，
验收 55/55 全过（阶段 1/3/5/7/8）。

来源：大流量上传/下载时 CPU 负载过高。实测根因三条，都不是「哪个进程失控」，
而是单核上被大量短命进程和重复开销压住。

- [x] 编译期关闭 `CONFIG_OPENSSL_ENGINE_BUILTIN_DEVCRYPTO` 与
      `CONFIG_OPENSSL_ENGINE_BUILTIN_AFALG`，并移除 `kmod-cryptodev`
      - 否则 libopenssl3 的每个进程都会打开 `/dev/crypto` 并逐个探测算法，
        内核没有对应 `.ko`，每探测一次 fork 一个注定失败的 `modprobe`
      - 设备实测：一次 `openssl enc` 822 次 fork；空载 `modprobe` 17~49 次/秒
      - x86 有 AES-NI，该引擎纯属开销；移除后 `modprobe=0`，TLS 正常
- [x] `luci-app-speedlimit` 热路径改写
      - 主机表 / 统计 / JSON / tc 各合并为单个 awk，tc 用 `-batch`（失败回退逐条）
      - 实测单次 `sync` 1373 → 36 次 fork，稳态 240 → 14 fork/秒
      - 验收：`tc class show` / `tc filter show` 与旧实现逐行一致，
        `live.json` 字段与主机数一致，`/etc/speedlimit/usage` 继续累加不清零
- [x] `wrtbwmon` 全链路移除（`wrtbwmon`、`luci-app-wrtbwmon`、i18n）
      - 与 `nlbwmon` 重复挂 netfilter 统计；曾被 procd respawn 出两个实例
      - `luci-app-onliner` 对它的依赖是上游误写，`tools/install-packages.sh`
        会去掉该依赖（其 Lua 代码并无引用）
- [x] mwan3 保留但改为单链路单成员，服务默认 disable
      - 上游默认 wan/wan6/wanb/wanb6 在单条 PPPoE 上产生 47 条 mangle 规则
      - 由 `packages/base-files-extra/97-mwan3-single` 写入
- [x] x86 target 默认包裁剪（`overrides/x86/Makefile`）
      - 去掉 `amd64-microcode`（机器是 Intel）、`kmod-drm-amdgpu`+`amdgpu-firmware`、
        整条 HDA/AC97 声卡栈
- [ ] `adguardhome` 包改为官方 v1.0.1 静态二进制
      - 版本号与二进制一致，避免 `opkg upgrade` 降级回 0.107.79
        （0.107.x 读不了 `schema_version: 35`）

## ADG 四项修复（沿用，必须在镜像里）

1. `overrides/adguardhome/etc/init.d/AdGuardHome`
   - `tcp_server` 从 uci 读取，缺省 `1`。上游写死 `0`，TCP/53 从不重定向。
2. 同文件 `lan_devs()`：只对 firewall `lan` zone 内接口的地址下规则
3. 同文件 `flush_rules()`：重建前按「dport 53 + 本服务端口」清空旧规则
4. `packages/base-files-extra/93-adguardhome-unify`
   - `bind_hosts: ["::"]` 双栈；写 `tcp_server=1`；加 `Block-ADG-WAN`

## 发版步骤

1. `./tools/sync-to-build.sh`（把仓库推进构建树，**不要手工拷贝**）
2. `/root/lede/build.sh`
3. 用 ESXi `lede-openwrt` 做升级验证（BIOS 启动 → 用非 EFI 的
   `ext4-combined.img.gz`，不要用 `-efi` 那个）
4. 逐项验收：
   - `ubus call network.interface.wan status` / 默认路由 / ping 外网
   - DNS：`nslookup ad.doubleclick.net 192.168.1.1` 返回 0.0.0.0，v4/v6 × UDP/TCP
   - ADG 版本 `v1.0.1`，`schema_version: 35`，`opkg list-installed adguardhome` 同为 1.0.1
   - TLS：`curl https://www.baidu.com`、`https://github.com` 200
   - `haproxy` / `uhttpd` / `ttyd` 运行，LuCI 可登录
   - `lsmod | grep cryptodev` 为空；`cat /proc/stat` 的 `processes` 增长 < 30/秒
   - speedlimit：`/usr/sbin/speedlimit sync` 前后 `processes` 差值 ≤ 60；
     `tc class show` 有每主机类；`live` 返回合法 JSON
   - mwan3：`/etc/init.d/mwan3 enabled` 返回非 0（未启用）；`iptables -t mangle -S | grep -c mwan3` 为 0
   - `wrtbwmon` 不存在
5. release 说明写明：DNS 重定向补齐 IPv6 与 TCP；speedlimit 与 cryptodev 的改动

## 历史

- `v24-20261202` 不含 ADG 四项修复，用那个镜像重刷会让 DNS 重定向退回
  「仅 IPv4 + 仅 UDP」，IPv6 客户端 DNS 直接不可用。确认该资产不再被引用。
