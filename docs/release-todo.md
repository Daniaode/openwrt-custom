# 下次发版必须确认的改动

发版（打 tag / 传 release 资产）前逐条核对，全部勾上再发。

## 本版（2026-12-06 下午）—— v28-20261206

- [x] 系统 → 备份/刷写固件：**恢复出厂设置**按钮现在会出现。上游只在
      `/proc/mtd` 有 rootfs_data 或根是 overlayfs 时渲染它，本镜像的 ext4 根
      两个条件都不满足，按钮从来没出现过；而且 stock `/sbin/firstboot` 在
      ext4 上什么都不做（实测 rc=255、无输出）
      - 新增 `/usr/sbin/factory-reset`：有 overlay 就交给 firstboot，否则解
        `/usr/lib/factory-defaults/config.tar.gz`（首次开机快照）
      - 新增 uci-defaults `99-factory-defaults` 拍快照
      - `overrides/luci-mod-system/.../flash.js` 加 `reset_available`
- [x] 在线更新恢复：三个原因叠在一起
      - 整个包的可执行位丢了（`online-update`、`90-online-update`、两个
        tests 都是 644）→ rpcd 报 helper missing
      - `menu.d/luci-app-online-update.json` 和 `rpcd/acl.d/...json` **从来没进过
        仓库**，所以侧栏没有入口
      - `check-manifest.sh` 要求过 init.d 和 status include，但两者都不存在；
        而 `Build/Compile` 被 luci.mk 覆盖，守卫根本没跑过
      - 结果：去掉自动检查（要常驻进程），菜单/ACL 补上，守卫改到
        `install-packages.sh` 里跑
- [x] open-vm-tools 12.0.0 → 13.1.10（上游最新）：需要刷新 0005（idLinux.c
      那段上游重写了）并删掉 0015（整段在 `#ifdef __i386__` 里，x86_64 根本不编）
- [x] `91-enable-vmtoolsd` 改成只在 VMware guest 上启用
- [x] 构建、刷机、验收（见下方 v28 结果）

## 本版（2026-12-06）—— 已发布 v27-20261206（测试版）

- [x] 检测条件弹窗：可拖动（表单已经超出居中的弹窗），Ping 目标和 DNS 域名都
      可以加多个，每行独立「测试」；DNS 行以前没有测试按钮
- [x] 策略路由拆成两侧：源地址/网段一栏；目的侧可同时用地址、域名、本地文件、
      远程链接（带刷新间隔）。源和目的同时有内容时走 nftables 打标，
      因为 `ip rule from` 表达不了「且只对某些目的地址」
- [x] 远程链接的副本存 `/etc/multilink/remote/<规则>.txt`，拉取失败继续用旧副本
- [x] 聚合页：成员手动添加/编辑/删除；权重下拉不再被整表刷新打断；
      新增「自动刷新状态」开关
- [x] 多拨页：说明「会话数 = 同时拨号的 PPPoE 会话数量」，会话表加
      「重连 / 断开」；手动断开的会话记录在 `/var/run/wanmgr/hold`，
      看门狗不再自动拨回去
- [x] 空载优化：状态周期 5→10 秒，ICMP 30 秒一次，链路故障时自动回到 10 秒
      节奏；路由下发改由 dirty 标记或探测结果变化触发；清理只遍历用过的表序号
- [x] 精简：移除 `nlbwmon`、`luci-app-nlbwmon`、`luci-app-onliner`、
      `luci-app-linkmon`、`luci-app-ramfree`、`luci-app-arpbind`
      （`luci-app-oui` 被 `luci-mod-admin-full` 依赖，不能删）
- [x] 新增 uci-defaults `98-wanmgr-defaults`：老配置 interval=5 且没有
      probe_interval 时自动迁移到 10/30，已是其它值则不动

修复的隐藏 bug（都是这轮才暴露）：
- 多拨签名把生成出来的 `multilink.vwanN` 段也算进去了，于是每次保存都会多
  重建一轮会话（先删后建），生成段在窗口期里读不到；签名改为只覆盖 dial 段，
  并在下发之后重算
- `ip rule del prio N` 只删一条，同优先级的兄弟规则永远留在系统里
- nft 的 set 元素必须用逗号分隔，之前用空格，**所有域名/文件规则的点集一直是空的**
- 判断「列表里有没有域名」的 `break` 写在 `&&` 外面，恒为真，域名规则被当成纯地址处理

验收：设备侧 pkg 15 / svc 7 / web 11 / policy 10 / balance 20 / dial 59，
浏览器 36 项，全部 PASS=0 FAIL。

空载（ESXi 虚机，30 分钟连续采样）：前 5 分钟 1 分钟均值 0.016，15 分钟值
0.008；30 分钟 1 分钟均值 0.069，毛刺来自 vmtoolsd（实测 4.5% 单核 CPU，
物理路由上不存在），暂停它后连续 3 分钟恒为 0.000。

已发布：<https://github.com/Daniaode/openwrt-x86/releases/tag/v27-20261206>
release id 470703730，`ext4-combined.img.gz` sha256
`fcbb75b2651f4f09c26edf82842bed29851d0cf85360c2c0e74d85276d4b0b7a`。

## 上一版（2026-12-05，测试版）—— v26-test1-20261205


测试版，等手动验证后再定正式版号。

- [x] 多链路四页的弹窗全部打不开（`ui.showModal` 第三参是 class 不是按钮数组，
      抛 InvalidCharacterError，弹窗只剩空壳）→ 三个视图改用本地 showForm()
- [x] `dial_clean` 删掉签名后，守护进程当成配置变更把会话原样重建
      → 改为把当前签名写回，签名公式抽成 `wm_dial_sig()`
- [x] 多拨看门狗只看 macvlan 设备是否存在，PPPoE 会话死了也判健康
      → 改查 `network.interface.<sec>.status` 的 `.up`
- [x] `/etc/openwrt_release_baked` 是 v24 时代手工放进 base-files 的文件，
      没有包拥有它，opkg 永不删除，于是每个新镜像都自称 v24、
      在线更新反复提示升级 → 删除该文件；镜像版本只由
      `luci-app-online-update` 的 `root/etc/online-update-current` 决定，
      本版同时把 tag 进位到 `v26-test1-20261205`、`min-tag-seq` 26
- [x] 新增 `tools/browser-ui-test.js`（headless Chrome / CDP，无 npm 依赖）
- [x] 新增 `tools/dial-no-bras-test.sh`（无 BRAS 的多拨结构测试）
- [x] `verify-multilink.sh` 增加第 6 阶段 `dial`
- [x] `browser-ui-test.js` 的聚合页断言原来一导航就数勾选框（标题是同步渲染的，
      成员表要等 `wanmgr.wans` 回来），rpc 稍慢就误报「没有成员勾选框」。
      改成等 20s 并在超时时打印页面正文，便于区分「真没 WAN」和「只是慢」
- [x] 新增 uci-defaults `97-mwan3-config-clean`：sysupgrade 保留配置时
      `/etc/config/mwan3` 会作为孤儿留下（mwan3 已整体移除，无程序读取），
      首次开机自动清掉并备份到 `/etc/mwan3.config.orphan`；重装 mwan3 则不动
- [x] 构建机 `/root/lede/build.sh` 的 download 阶段从来没传过 make 目标，
      `run_phase download` 实际执行 `make -j16`（默认 world），每次发版白跑
      一轮全量编译。改为 `run_phase download download`，实测该阶段从 20 分钟
      降到 1 分 48 秒

验收：设备侧 pkg 15 / svc 7 / web 11 / policy 10 / balance 20 / dial 59，
浏览器 22 项，全部 PASS=0 FAIL。

## 上上一版（2026-12-05，负载与转发优化）—— 已发布 v25-20261205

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
- [x] mwan3 已整体移除（v26）：功能并入 `wanmgr` 的四页「多链路」
      - `97-mwan3-single` / `91-mwan3-autoconf` 与对应 override 一并删除
      - 升级后 `/etc/config/mwan3` 可能作为孤儿文件留下，无程序读取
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
   `ext4-combined.img.gz`；squashfs 版同样可 sysupgrade，两者都验过）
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

### v28 结果（2026-12-06 12:xx 实测）

- 镜像：`openwrt-x86-64-generic-ext4-combined.img.gz` sha256
  `83ab8e057da877b5a6a150a132003609db177a318a880dd34e5ea56092e987eb`
  （第一次构建 `7d464be3…` 作废：factory-reset 用 `[ -d /rom ]` 判断 overlay，
  而 base-files 在 ext4 上也建了一个空 /rom，于是走了 stock 路径、什么都不做）
- 设备侧 `verify-v28.sh`：24 PASS / 0 FAIL；`RESET_GO=1` 真跑重置：12 / 0
- `verify-multilink.sh all`：45 PASS / 0 FAIL（balance 20/0，dial 59/0）
- 浏览器（headless Chrome，走 SSH 隧道）：45 PASS / 0 FAIL
- 一个已知的测试自身问题：模板字符串里的 `/\s+/` 会被 JS 吃掉反斜杠，
  变成 `/s+/`，把正文里的 s 全换成空格——断言别写成那样

### 空载（v28）

见 release body。要点：测量期间的 gexec 轮询本身会把 1 分钟负载抬到
0.08~0.10，静止测（30 分钟不碰机器）才是 0.03~0.05。

已发布：<https://github.com/Daniaode/openwrt-x86/releases/tag/v28-20261206>
release id 470934877，`ext4-combined.img.gz` sha256
`83ab8e057da877b5a6a150a132003609db177a318a880dd34e5ea56092e987eb`，
manifest sha256 `98fd56f6348daa7948106f6ccc67d866fef975d2ae7a356f8c527913349164df`。

### v29：IPv6 前缀反复变动（在 192.168.8.1 上定位）

现象：LAN 地址频繁换前缀，`br-lan` 长期挂着一个 deprecated 地址。

两个原因叠在一起：

1. **PPPoE 上两个 DHCPv6 客户端**。`wan.ipv6=auto` 让 `ppp6-up` 注册
   `wan_6`，而 `wan6`（早期 fix-ipv6 把它绑到了 `@wan`）也在跑 odhcp6c。
   实测两个进程：`-P0 -t120`（wan_6）与 `-P0 -k -t120`（wan6），父进程都是
   netifd。各拿一个 PD，LAN 同时挂两个 /62。
   修法：`98-wan6-dedup`（uci-defaults，装机和升级各跑一次）在 pppoe +
   `wan6.proto=dhcpv6` + 未禁用时设 `wan.ipv6=0`，只留 wan6。
   实测重拨后 `odhcp6c` 2→1，wan6 立刻拿到地址与 /62，LAN 前缀不变。

2. **linkmon 的 IPv6 自愈把链路拨进死循环**。pppoe 分支是 ifdown/ifup 整条
   会话，必然换 PD；而 IPv6 起来要 30~180 秒，原判定是「1 次失败 + 60 秒
   宽限」。日志里 07:26:41 / 07:27:15 / 07:29:49 连拨三次。
   修法：连续 2 次失败才动作、动作后 180 秒静默、两次动作间隔 300 秒、
   pppoe 每次故障只重拨一次、IPv4 也断时不碰 IPv6。

顺带查明：`packages/base-files-extra/fix-ipv6.init` 是归档件（commit
`ba96be5` 明确写了 archive），install-packages.sh 不会安装它，改它对镜像无效。
设备上那份是旧镜像装的，仍在 /etc/init.d/fix-ipv6 里跑。所以去重逻辑必须放进
`[0-9][0-9]-*` 的 uci-defaults。

注意：poppoe 重拨会换公网 IPv4，连着这台机器的隧道要断 2~3 分钟才恢复；下次
做这类实验前先把命令丢后台，别把 ssh 挂在上面。

#### v29 交付

- `98-wan6-dedup` 进镜像（base-files uci-defaults，装机和升级各跑一次）
- `packages/linkmon/files/linkmon.sh` 去抖；**该包不在镜像里**（上一轮空载优化
  移除了 `luci-app-linkmon`，daemon 也没启用），修复留给将来重新启用时用
- `verify-v28.sh` 的内置标签断言改成「格式 + 序号 ≥ 28」，否则每次发版都会
  把下一版判成 FAIL
- `verify-v29.sh`：去重脚本用桩 `uci` 跑本体，覆盖 pppoe 修改、非 pppoe 不动、
  wan6 禁用不动、幂等四种情况
- 验收（刷 v29 的 lede-openwrt）：v29 7/0、v28 回归 24/0、多链路 45/0、
  浏览器 45/0

已发布：<https://github.com/Daniaode/openwrt-x86/releases/tag/v29-20261208>
release id 473159882（正式版，非 prerelease），5 个资产 201；
`ext4-combined.img.gz` sha256
`332296894915473be8b121d0c1cd51528bc80ee7a8b68c6fc7289fd4481fffd0`，
manifest 561 行 sha256 `98fd56f6…`。

### 发版后的主页同步（v29 起固定步骤）

发布资产之后必须同步 GitHub 主页仓库 `Daniaode/openwrt-x86`，否则首页还停在旧版本：

```sh
./tools/sync-release-repo.sh v29-20261208 R26.12.8 --push
```

脚本只做机械部分：`manifest/`、`RELEASE_SHA256SUMS`、README「当前版本」表
（版本标识 / baked tag / 包总数 / kmod / luci-app / 中文语言包）。
README 正文（开头那段"最新为 vNN…"、「本版重点」）和 `RELEASE_NOTES.md`
是叙述，脚本不猜，手工写。

`DISTRIB_REVISION` 由构建日期决定（`R<yy>.<mm>.<d>`），所以脚本要显式传，
不要从 `version.buildinfo` 取（那是 `r8201-<sha>`，不是这个值）。

## 本版（2026-12-18）—— v30-20261218（测试版）：AdGuardHome + PassWall DNS 冲突

背景：固件默认（`93-adguardhome-unify`）打开 AdGuardHome 且是「重定向 53 端口到
AdGuardHome」模式；再启用 PassWall 导入 hy2 节点后，两者都在抢 53：

- **PassWall 赢**：它的 nft 链挂在 `dstnat-1`（比 iptables nat 的 `dstnat` 早），
  `dns_redirect=1`（PassWall 默认）时先把 LAN:53 劫到自己的 dnsmasq(11400)，
  AdGuardHome 一个查询都收不到（iptables 计数不涨），过滤静默失效。
- **AdGuardHome 赢**（`dns_redirect=0`，192.168.8.1 上就是 0）：AdGuardHome 拿到
  查询后直接发自己的上游（223.5.5.5 等），绕过 chinadns-ng。实测
  `www.youtube.com` 解析到 `69.171.235.22`（污染 IP），chinadns-ng 的
  1.1.1.1:53 转发计数不动 → `psw_gfw` / `psw_chn` 集合填不上，分流失效。

修法：固定成一条链，两边都不丢：

```
LAN:53 -> iptables(ADG redirect) -> AdGuardHome:5553 -> 127.0.0.1:53 dnsmasq
       -> chinadns-ng:15353（passwall 开着） / ISP DNS（关着）
```

- 新增 `/usr/sbin/dns-stack-sync`（`packages/base-files-extra/root`）：AdGuardHome
  启用且 redirect 模式时，把 yaml 的 `upstream_dns` 改成 `127.0.0.1:53`，并把
  `passwall.@global[0].dns_redirect` 设 0；幂等，非 redirect 模式不动
- `93-adguardhome-unify` 末尾调用它（升级后首次开机就会修正）
- `overrides/adguardhome/etc/init.d/AdGuardHome`：`start_service` 起进程前调用
- `overrides/passwall/etc/init.d/passwall`：`start`/`restart` 读配置前调用
  （用户手动把「DNS 重定向」打开也会被压回 0）
- `tools/verify-v30.sh`：桩 uci 单测（改上游 / 压 dns_redirect / 幂等 / 非
  redirect 不动 / 无 passwall 只改上游）+ 运行时链路断言（含 netns LAN 侧查询）

验收：见下方结果。

#### v30 交付与验收

- 镜像 `openwrt-x86-64-generic-ext4-combined.img.gz` sha256
  `10b70f9433a71477c344e009399c0d4de268879f3613b0e274fe5d295721af6b`
  （197,600,160 字节，md5 `ffe0b4ed1022591b8b95a55a6f773b3a`）
- 升级路径验证：刷机前把测试机改回坏配置（passwall `dns_redirect=1`、
  yaml 上游 223.5.5.5），刷 v30 后首次开机自动修正为 `dns_redirect=0`、
  上游 `127.0.0.1:53`
- 运行时守卫：passwall `dns_redirect=1` + restart → 被压回 0（`PSW_DNS` 空）；
  yaml 上游 223.5.5.5 + restart AdGuardHome → 改回 `127.0.0.1:53`
- 验收：verify-v30 16/0、verify-v28 回归 24/0、verify-v29 回归 3/0；
  LAN 侧 `www.youtube.com` → 142.251.150.4（真实 IP）、`www.google.com` 经代理
  200、`www.baidu.com` 直连 200、`doubleclick.net` → 0.0.0.0
- 注意（首刷后一次）：第一次刷完 v30 后 rpcd 卡死（`ubus call uci/session`
  全部超时，rpcd 阻塞在 pipe 读），passwall 的 lua 读不到 uci → hysteria
  配置生成为空、没起来；`/etc/init.d/rpcd restart` 后恢复，随后重启整机
  两次均未复现（rpcd 一直健康）。怀疑是首次开机 uci-defaults 阶段重启
  AdGuardHome 与 rpcd 启动的时序问题，未能复现，先记录。

测试版已发布（prerelease）：
<https://github.com/Daniaode/openwrt-x86/releases/tag/v30-20261218>
release id 486728838，5 个资产 201；`ext4-combined.img.gz` sha256
`10b70f94…`，manifest 561 行 sha256 `98fd56f6…`（与 v29 相同，包集合没变）。

## 本版（2026-12-18）—— v31-20261218（测试版）：DNS 分流 + 插件升级 + speedlimit 修复

### 1. AdGuardHome + PassWall：国内解析走 AdGuardHome，海外全部走 PassWall

升级后的插件（passwall 26.12.13、AdGuardHome v1.0.2）用配置就能做到，无需改源码：

- AdGuardHome：`redirect='none'`（不再劫持 53），yaml `upstream_dns: 223.5.5.5`
- passwall：`dns_redirect=0`、`direct_dns_mode=udp`、`direct_dns=127.0.0.1:5553`、
  `chinadns_ng_default_tag=gfw`

链路：

```
LAN:53 -> dnsmasq:53 -> chinadns-ng:15353
   ├─ 国内（chnlist）-> AdGuardHome:5553（过滤）-> 223.5.5.5
   └─ 其它           -> tcp://1.1.1.1（经代理）
```

`dns-stack-sync` 按这条链路重写（AdGuardHome+passwall 同时启用时自动配；
passwall 关掉时回到 AdGuardHome 重定向 53、上游 dnsmasq；AdGuardHome 关掉时
还原 passwall 的直连 DNS）。AdGuardHome init 的 sync 调用挪到 `config_load`
之前，这样 redirect 的改动在同一次启动里生效。

VM 实测：baidu/qq 经 AdGuardHome（querylog upstream 223.5.5.5）、
doubleclick.net（在 chnlist）被 ADG 拦成 0.0.0.0、youtube/google 走
chinadns-ng 远程 DNS（142.251.x 真实 IP）、curl google 200 / baidu 200。
注意：海外域名不再经过 AdGuardHome（过滤只对 chnlist 内的域名生效）。

### 2. 插件升级到最新版（随 v31 一起编译）

| 包 | 旧 | 新 |
|---|---|---|
| luci-app-passwall / i18n | 26.11.23 | 26.12.13（上游 main 整包 vendored 到 `overrides/passwall-pkg/`） |
| adguardhome | 1.0.1 | 1.0.2 |
| xray-core | 26.10.17 | 26.11.9（用 feed 版 Makefile + patches） |
| sing-box | 1.14.6 | 1.14.10 |
| mihomo | 1.19.32 | 1.19.35 |
| hysteria | 2.13.0 | 2.14.1 |
| chinadns-ng | 2025.08.09 | 已是最新 |

### 3. speedlimit 修复

- `uci_load()` 之前只把 `uci show` 存 shell 变量，没写 `$RUNDIR/uci.dump`，
  而 hosts.awk / live.awk 读的是文件 → **配置主机限速/优先级被忽略**
  （`speedlimit set ... down=10 up=5` 后 live.json 仍是 0/0，tc class 默认）。
  现在 `uci_load` 会写 uci.dump。
- 踢下线后仍显示在线：`online` 来自 `/proc/net/arp`（踢下线只 drop 包，ARP
  条目还在）。live.awk 读 uci 的 kick 段（未过期）：`online=false` + 新增
  `kicked:true`；JS 显示「已踢出」徽章且不计入在线数。

#### v31 验收结果（lede-openwrt，v30 -> v31 升级）

- 镜像 `openwrt-x86-64-generic-ext4-combined.img.gz` sha256
  `dd98f50f11f3cb9390cb6055e397a8b74f1d4ea87e9fef46687d7c2a4d0582ae`
  （198,130,425 字节，md5 `bd24c5d997571c0e00fd40bc358d940b`）
- 版本：passwall 26.12.13-r1、adguardhome 1.0.2-1（二进制 v1.0.2）、xray-core 26.11.9-2、
  sing-box 1.14.10-1、mihomo 1.19.35-2、hysteria 2.14.1-1
- verify-v31：26/0（桩 uci 单测 8 + 运行时 14 + speedlimit 4）
- verify-v28：24/0；verify-v29：3/0；浏览器 45/0
- speedlimit 实测：`speedlimit set 192.168.1.50 down=10 up=5` 后 live.json down=10/up=5、
  tc class 2500Kbit/10Mbit；kick 后 live.json `online:false,"kicked":true`、ping 100% 丢包

测试版已发布（prerelease）：
<https://github.com/Daniaode/openwrt-x86/releases/tag/v31-20261218>
release id 487936233，5 个资产 201；`ext4-combined.img.gz` sha256
`dd98f50f…`，manifest sha256 `ec7ac5c6…`。

## 2026-12-19 现场问题：AdGuardHome 报错

用户从 Win10 虚拟机（192.168.1.118）测试时看到 AdGuardHome 报错，日志定位到三处：

1. `/tmp/AdGuardHome.log` 5 条 `[error] webapi: http error ... POST /control/login status=403
   ip=192.168.1.118 err="invalid username or password"`（13:09 ×3、13:40-13:41 ×2）
   → 登录密码不对。AdGuardHome 后台凭据是 **admin / password**（用 bcrypt 对
   `/etc/AdGuardHome.yaml` 的 `$2y$10$I5mN…` 校验过）。
2. logread 每次启动都有 `daemon.err AdGuardHome: WARNING: ADGUARD HOME OPTION -p IS
   A NO-OP AND TO BE REMOVED` → 初始化脚本还给 v1.0.2 传 `-p 3000`（已废弃，无效）。
   改成 `--web-addr 0.0.0.0:$httpport`（`--help` 里的正式参数，顺带让 LuCI 的
   「浏览器管理端口」选项重新有意义）。
3. logread 点「更新核心」后出现 `daemon.err procd: instance nobackup not found`
   → `update_core.sh` 调 `/etc/init.d/AdGuardHome stop nobackup`，rc.common 的
   procd 版 `stop()` 把参数当实例名传给 `procd_kill`。改成
   `NOBACKUP=1 /etc/init.d/AdGuardHome stop`，`stop_service` 同时认
   `$1 != nobackup` 和 `$NOBACKUP != 1` 来跳过备份。

两处都在 override 里：`overrides/adguardhome/etc/init.d/AdGuardHome`、
`overrides/adguardhome/usr/share/AdGuardHome/update_core.sh`（apply.sh 新增拷贝）。

VM 实测：AdGuardHome 命令行变成 `--web-addr 0.0.0.0:3000`，重启后 logread 无 `-p`
告警；`NOBACKUP=1 stop` + `start` 无 `instance nobackup not found`；`/control/status`
和 `http_port:3000` 正常。

### 2026-12-19 追加：AdGuardHome 设置页保存报 `error!backup dir is a file`

- 现象：在 LuCI → AdGuardHome 里把重定向改成「重定向 53 端口到 AdGuardHome」并保存，
  提示 `error!backup dir is a file`。
- 原因：`luci-app-adguardhome` 的 CBI `backupwdpath` 字段校验是
  `nixio.fs.stat(value,"type")=="reg"`。uci 里没设 `backupwdpath` 时表单取默认值
  `/usr/bin/AdGuardHome` —— 在 ruFeng 原始布局里那是目录，但我们固件里
  `/usr/bin/AdGuardHome` 就是二进制文件本身（`stat type = reg`）→ 校验失败。
- 修复：`93-adguardhome-unify` 里设置
  `backupwdpath='/etc/AdGuardHome/backup'` 并 `mkdir -p`。VM 实测
  `nixio.fs.stat` 类型：backup=dir、/usr/bin/AdGuardHome=reg → 校验通过。
- 注意：v31 链路下（AdGuardHome + PassWall 同启）`dns-stack-sync` 会把 `redirect`
  拉回 `none`（日志 13:45/13:50 的 `AdGuardHome redirect -> none` 就是保存后重启
  触发）——这是「国内走 AdGuardHome、海外走 PassWall」的设计前提。想回到 v30 的
  「AdGuardHome 重定向 53」需要改 dns-stack-sync 的设计。

## 本版（2026-12-19）—— v32-20261219：DNS 双模式 + 释放内存 + speedlimit 删除/自适应 + 转发调优

### 1. DNS 双模式（dns-stack-sync）

- **同开（AdGuardHome + PassWall）**：redirect=none；国内 → AdGuardHome（过滤）→ 上游，
  海外 → passwall 远程 DNS（`chinadns_ng_default_tag=gfw`）。
  yaml `upstream_dns` 不再被改写成单个 223.5.5.5：只去掉回环条目
  （127.0.0.1 / localhost / ::1），保留用户自己加的多条上游（并行解析/负载模式由 ADG 管），
  清空才兜底 223.5.5.5。
- **单用 AdGuardHome（passwall 关）**：redirect=redirect（劫持 53，过滤全部域名），
  yaml `upstream_dns` **一个字不动**（用户在 ADG 里加的 DNS 原样用）。
- AdGuardHome 关：还原 passwall 的 direct_dns。

### 2. 释放内存（新包 luci-app-memrelease）

- `/usr/sbin/memrelease {status|now|config|set|cron}`：`sync; echo 3 > drop_caches`；
  维护 `/etc/crontabs/root` 里带 `# mem-release` 的定时项（按 uci 间隔 1/2/4/6/8/12/24 小时）
- uci `/etc/config/memrelease`：`enabled=1 interval=4`；`91-memrelease` uci-defaults 装机时写 cron
- rpcd ucode `luci.memrelease`：status / config / release / set_config
- LuCI 菜单「系统 → 内存释放」：内存数据、立即释放、间隔设置

### 3. speedlimit 删除终端 + 页面自适应

- 后端：`speedlimit del <ip> [mac]`（清 host 配置段、KNOWN 保留项、usage、DHCP 租约并重启 dnsmasq）；
  rpcd 新方法 `del_host`
- 前端：操作栏加「删除」按钮（确认弹窗）；去掉 `min-width:1150px` + `overflow-x:auto`，
  表头/单元格允许换行、按钮 `flex-wrap`，窗口再窄也不用横向拖动

### 4. 转发调优

- `packages/base-files-extra/root/etc/sysctl.d/99-forwarding.conf`：
  default_qdisc=fq、tcp_fastopen=3、somaxconn/netdev_max_backlog、
  tcp_mtu_probing=1、tcp_slow_start_after_idle=0、notsent_lowat、
  rmem/wmem 32M、nf_conntrack_max=262144、established 超时 3600
- 基线（测试机 LAN netns → 大陆镜像，单连接 / 4 并发）：
  tencent 58 MB/s / 98 MB/s，aliyun 28 MB/s，CPU 4.5%（非瓶颈；瓶颈在链路/对端）

#### v32 验收结果（lede-openwrt，v31 -> v32 升级，最终镜像）

- 镜像 `openwrt-x86-64-generic-ext4-combined.img.gz` sha256
  `70a5a77b122b2a93fd841e7c07915b7ef1ae8e138d9b938ea5f48e913bb7760a`
  （198,137,543 字节，md5 `e1e3a3417acddfcb85ff0e331693a13c`）
- verify-v32：48 / 0（dns-stack-sync 桩 7 + 运行时 DNS 11 + 释放内存 12 + speedlimit 6 + sysctl 6 + 版本 7）
- verify-v28：24 / 0；verify-v29：3 / 0；浏览器 50 / 0（含内存释放页 5 项、限速页 3 项）
- 修掉两个构建坑：
  - `luci-app-memrelease/Makefile` 缺 `# call BuildPackage` 标记 → scan.mk 扫不到包（不进镜像）
  - 99-forwarding.conf 里 `default_qdisc=fq` 在无 sch_fq.ko 时报错并让 busybox sysctl 中止后续项 → 删掉该行
- 转发调优后测速（no-shape，同一方法）：single 62.3 MB/s（前 58）、4 并发 100.6 MB/s（前 98）、
  router 45 MB/s（前 62，CDN 波动）；CPU 4.5% —— 瓶颈在链路/对端不在转发

**v32 正式版已发布**：<https://github.com/Daniaode/openwrt-x86/releases/tag/v32-20261219>
（release id `488925912`，prerelease=false，5 个资产 uploaded；manifest sha256 `22ba99b4…` 往返一致）

## 2026-12-20 —— v33：修复「上行限速对代理流量不生效」

真机复现（Win10 192.168.1.118 + Edge 跑 wangsuceshi.bmcx.com，上下行均限 5Mbit）：
- 下载 3.46 Mbps ✅（限速生效）
- 上传 24.81 Mbps ❌（不生效）

原因：wangsuceshi 的 `upload_urls` 是 Ookla 公共测速点（hgc.jp / clouvider 等国外 IP）。
上行限速靠 **LAN 口 ingress skbedit mark → WAN 口 egress HTB 按 fw(mark) 分类**；
走 passwall 代理（tproxy）的上传由路由器本地代理进程重新发往节点（mark=0x50005731），
每主机的 mark 丢失 → HTB 默认类 9998 → 不限速。下载不受影响：下行按 LAN 口 egress 的
目的 IP 分类，代理回来的包照样进对的主机类。

修复：speedlimit 对配置了上传限速（up/gu>0）的主机，在 prerouting 前段
（priority mangle - 5，先于 passwall 的 mangle - 1）加 nft meter 按源 IP 令牌桶
police（超速丢包，TCP 自行回落）：
- `nftup.awk` 生成 `flush chain` + `add rule inet speedlimit ul_police ip saddr <ip>
  meter sl_u_<id> { ip saddr limit rate over <ceil_up/8> kbytes/second burst <1/4> kbytes } drop`
- 直连流量同时还有原 HTB 整形，两道在同一个限速附近；代理流量靠这道兜住
- `nft_init`/`rebuild_hosts`/`rebuild_hosts_cmds` 建链/更新；定时限速 gu 的 up 同样计入

真机验证（同机同站）：
- 上传 4.36 Mbps ✅、下载 4.10 Mbps ✅
- netns 直连上传仍 4.78 Mbps ✅（HTB 未受影响）

### v33 验收（v32 -> v33 升级，最终镜像 198,131,994 字节）

- verify-v33：8 / 0（nft 兜底链/集合/规则 5 项 + 直连分类器 2 项 + 下行类 1 项）
- verify-v32 回归：48 / 0
- 真机复测（Win10 192.168.1.118 + Edge 跑 wangsuceshi，5Mbit 上下限）：
  上传 4.41 Mbps ✅ / 下载 4.16 Mbps ✅
- luci-app-speedlimit 1.0.0-r2

v33 正式版已发布：<https://github.com/Daniaode/openwrt-x86/releases/tag/v33-20261220>
（release id `489366040`，prerelease=false，5 资产 uploaded；ext4-combined sha256 `b6577a6c…`，manifest `5de040fa…` 往返一致）

## 2026-12-20 待入下个版本：verify 脚本去硬编码端口

- `verify-v30/v31/v32.sh` 里 `grep 'server=127.0.0.1#15353'` 改为读
  `/tmp/etc/passwall/acl/default/chinadns_ng.conf` 的 `bind-port` 再比对；
  passwall 的 chinadns-ng 端口是 `get_new_port 15353` 动态取的，被占会顺延 15354…，
  写死 15353 会误报 FAIL（功能不受影响）。
- `verify-v32.sh` 里 `127.0.0.1:5553` / `--to-ports 5553` 同样改为从
  AdGuardHome yaml `dns.port` 动态读取（默认 5553）。
- VM 模拟端口顺延（两处 conf 改 15354）验证：verify-v32 仍 48/0 且打印「端口 15354」；
  恢复后 48/0。

## 2026-12-20 待入下个版本：speedlimit 删除/提示 + passwall 分流/ACL 结论

### speedlimit
- **删除后在线主机仍显示**：根因——在线主机的 ARP/邻居还在，`hosts.awk` 每轮从 ARP 重新发现 → 行又回来。
  修法：`do_del` 追加 `hidden_add`（写 `/etc/speedlimit/hidden`：`ip|mac|until`，默认 TTL 86400s）
  + `ip neigh del <ip>` + `flush_flows`；`hosts.awk` 读 hidden 抑制 ARP/KNOWN/配置来源的行，
  直到重新拿到 DHCP 租约（leases 命中即撤销隐藏）或再次「保存限速 / 改名」（`hidden_del`）。
  VM 实测（netns .50 在线）：del 后 live.json 无 .50（ARP 仍存在也压住），KNOWN 同步删。
- **保存成功提示不消失**：`ui.addNotification(...)` → `ui.addTimeLimitedNotification(..., 3000, 'info')`
  （错误类 5000ms）；speedlimit.js 共 6 处。LuCI `ui.js` 里该方法存在（自动 fade-out + remove）。
- PKG_RELEASE 2 -> 3。

### passwall
- **代理列表**（`/etc/passwall/rules/proxy_host` → `/tmp/etc/passwall_tmp/user_rules/proxy_host`）：
  实测加 `www.qq.com` + 重启（UI 保存会置 `flush_set=1` 触发重建）→ chinadns-ng 走 proxylist
  → 经 trust DNS 解析（得到 43.169.32.67）→ 进 `psw_black` → nft PSW_NAT `redirect to :1041`
  → 代理节点出去（conntrack 证实）。**生效**。注意：CLI 改文件不置 flush_set 时缓存不会重建。
- **访问控制**：`passwall.@global[0].acl_enable=0`（默认关）→ 没开自然不生效。
  临时开 `acl_enable=1` + 规则（source 192.168.1.50, mode=1 Proxy, use_global_config=1）：
  nft 生成 ACL 规则（按源 IP 的 PSW_MANGLE/PSW_NAT 规则，acl-test 注释），nft trace 命中 ACL 规则
  → 流量按 chn_list=direct 走直连（baidu 200）。→ 功能正常；测完已还原（acl_t1 删除、acl_enable=0）。
  注意：ACL 规则里若自己选节点（不用 use_global_config）需要该节点/独立 DNS 能起来，否则等同没配。

## 2026-12-21 v34 计划：双模式（路由 / 旁路网关）兼容

### 旁路网关（单臂）测试拓扑（已搭好并验证过）
- netns `mr` 当主路由：veth(mrlan 192.168.1.1/24) 进 br-lan + eth1 上 macvlan mvw(172.16.99.250/24) 出网（iptables MASQUERADE）；box 改 br-lan 192.168.1.2 + 网关 192.168.1.1、删 network.wan/wan6、eth1 无 IP（但保持 up 供 macvlan）；Win10 网关/DNS 指 192.168.1.2。
- 注意：network reload 后要把 mrveth 重新 `ip link set mrveth master br-lan`（netifd 重建 br-lan 会踢掉桥员）；
  `network reload` 后需 `/etc/init.d/passwall restart` 才会为新拓扑重建 nft/策略路由；Windows 另有 172.16.99.55 网卡，
  测 bypass 时要先 disable 该网卡（否则到 172.16.99.x 的目标会走直连不走旁路网关）。

### 已发现并修复：speedlimit 上行在旁路模式不生效
- 原来上行只认 `_WAN`(eth1) egress 的 HTB（靠 LAN ingress skbedit mark 分类）。旁路没有 WAN，且上行
  也从 LAN 口 egress（同一端口进出）→ 上行限速失效。
- 修：`_prepare` 判 `_BYPASS`（默认路由走 LAN 且无 WAN 默认路由）→ `_UPD=""`；
  `tree_build` 旁路时 LAN 口根类带宽按 down+up 合计，不建 WAN 树；
  `tcgen.awk`/fallback 旁路时在 LAN 口同一棵树里加「上行类」classid `id+1000`（前源 IP u32 过滤 prio2），
  下行仍按目的 IP（prio1）；`sync_stats` 旁路时从 LAN 口 classid>=1000 读上行计数（减 1000）；
  `write_sig` 加 `bypass:` 字段（切模式会重建）。
- 真机实测（Win10 经旁路网关 192.168.1.2，上下行 5Mbit）：下载 4.57 / 上传 4.75 Mbit ✓（原 424 / 700）。
  路由模式回归：上行类不生成、行为不变（待 v34 verify 复核）。

### 旁路模式其它功能实测（未改代码）
- DNS 链：dnsmasq→chinadns-ng→ADG / trust 正常（baidu/youtube/google 均能解）；代理下载 200。
- passwall 代理：Win10 curl google 200（conntrack 走 1041）✓；切换拓扑后需 passwall restart。
- flowtable 设备自动变 `{br-lan}`；linkmon 不在镜像里（上轮已移除）；wanmgr 沉默不报错。
- 发现：verify-v32 的「AdGuardHome 过滤生效」用 doubleclick（依赖旧 chnlist）——14:59 规则更新后
  chnlist 不再含 doubleclick（改走 default-tag gfw→trust，不过滤）→ 两种模式下该断言都会假 FAIL，
  v34 verify 改成直接查 ADG 5553（0.0.0.0）+ 选一个仍在 chnlist 的广告域。

## 2026-12-21 v34 内容（待构建）
- verify-v32: AdGuardHome 过滤断言改稳（直查 ADG :5553 + 动态挑 chnlist∩过滤列表域名）
- tools/verify-v34.sh 新增：双模式断言（路由/旁路）+ v33 回归
- 已含：verify 动态端口(6df7f21)、speedlimit 删除隐藏+提示 3s(c2ac706)、speedlimit 旁路上行(5e618d0)
- 标签 v34-20261221（min-tag-seq 34）

### v34 验收结果（2026-12-21）
- verify-v32 49/0；verify-v33 8/0（有 5Mbit 主机时）；verify-v34 路由 9/0、旁路 15/0
- 真机 Win10 路由模式：DNS baidu/youtube ✓，google 200 ✓（flushdns 后），限速 5Mbit → 下载 4.59 / 上传 4.33
- 真机 Win10 旁路网关：DNS ✓，google 200 ✓，下载 4.59 / 上传 4.78
- v34 正式版已发布：https://github.com/Daniaode/openwrt-x86/releases/tag/v34-20261221
  （release id 490298153，prerelease=false，5 资产 uploaded；ext4-combined sha256 061b284e…）
- 注意：sysupgrade 会清 /root（bypass 测试备份没留），恢复路由配置是手写 uci（lan 192.168.1.1 / 删 gateway,dns / 加回 wan+wan6 dhcp/dhcpv6）
- README 已更新（双模式说明 / 功能组件 / 验收脚本）

## 2026-12-21 23:3x 新问题（v35 待办）

### 1. 保留配置升级后 root 密码被重置成默认
根因：`packages/base-files-extra/95-root-shadow-fix`（装到 /etc/uci-defaults，保留配置升级后会再跑一次）
检测到 `/etc/shadow` root 哈希是 `$1$`(MD5) 就替换成固定 SHA-512（即默认口令 "password"）。
实测本固件 musl 1.2.5 自带 crypt_md5（crypt_r.c `$1$` → __crypt_md5），用 ubus session login 验证：
MD5 哈希的 "testpw" 登录成功、原密码失败 → MD5 验证正常，脚本的替换完全没必要。
修复：删除 95-root-shadow-fix（仓库已移除，install-packages.sh 下次同步会 prune）。
验证（待 v35 构建后）：改一个自定义密码（MD5 & SHA512 各一次）→ 保留配置 sysupgrade → 密码不变仍可登录。

### 2. passwall dns_shunt 换 dnsmasq / smartdns 时 ADG+分流是否生效（排查中）
- 现状 dns-stack-sync 写死 chinadns-ng 配套：`dns_redirect=0` + `direct_dns=127.0.0.1:5553` + `chinadns_ng_default_tag=gfw`。
- **dns_shunt=dnsmasq 实测（23:29）**：passwall 走 `dns_redirect=0` 分支（helper_dnsmasq stretch/add_rule 写主 dnsmasq 规则），
  生成 `/tmp/etc/passwall/acl/default/dnsmasq.d`（**符号链接** → `/tmp/etc/passwall_tmp/dnsmasq_default`），
  其中 `001-server.conf` 的 gfw/代理域名 → 127.0.0.1#15353（它临时起的 chinadns-ng -d gfw 远程侧）、
  `ipset.conf` 的 nftset=/.domain/4#inet#passwall#psw_chn…；`dnsmasq-passwall.conf` 有 server=127.0.0.1#5553(ADG)。
  但是：主 dnsmasq 在 ujail 里挂载 addnmount 时碰到符号链接 → `cannot access directory ...dnsmasq.d: No such file or directory`
  → dnsmasq FAILED to start → crash loop → **DNS 全挂**。→ 需要修（真目录/挂载真实目标路径/去掉该符号链接）。
- smartdns：待测。

### 2b. dnsmasq shunt 修复（2 层根因）
1) helper_dnsmasq.lua: `USE_CHINADNS_NG==0` 时原来是 `fs.symlink(CACHE_DNS_PATH, TMP_DNSMASQ_PATH)`；
   dnsmasq 在 ujail 里 addnmount 挂的是链接路径，目标不在 jail → `cannot access directory` → crash loop。
   改为真目录 + `cp -a CACHE_DNS_PATH/. TMP_DNSMASQ_PATH/`（lua 注释注意是 `--` 不是 `#`）。
2) 本树 package/network/services/dnsmasq/files/dnsmasq.init 不读 uci `addnmount`（EXTRA_MOUNT 只来自 addn-hosts 等）
   → `dhcp.@dnsmasq[0].addnmount` 被忽略 → jail 里仍看不到目录。
   修：overrides/dnsmasq/files/dnsmasq.init 打补丁（EXTRA_MOUNT="" 后加 `config_get EXTRA_MOUNT "$cfg" addnmount`），
   apply.sh 加 copy 行。
3) 实测（VM v34 + 部署两文件，dns_shunt=dnsmasq）：dnsmasq 正常起；baidu 解析 ✓；doubleclick→0.0.0.0（ADG 过滤 ✓）；
   google 解析 ✓（一度 timeout 是 hysteria 刚重启的瞬态）；curl google 200 ✓；psw_chn/gfw 集合有元素 ✓

### 2c. smartdns shunt 实测（部分生效）
- smartdns 正常起；baidu/google 解析 ✓；psw_chn/psw_gfw 有元素 ✓；curl google ✅（待再确认）
- ❌ ADG 过滤不生效：smartdns.conf 里 `server 223.5.5.5 -group direct`、`domain-rules /./ -nameserver direct`
  （direct 组用的是 223.5.5.5，不是 ADG 127.0.0.1:5553）→ doubleclick 返回真实 IP
  原因：app.sh 只在 `ENABLED_DEFAULT_ACL=1 && DNS_SHUNT=smartdns` 时才把 smartdns_direct_dns 设为 LOCAL_DNS(direct_dns=ADG)；
  当前全局节点非 nodes/socks → ENABLED_DEFAULT_ACL=0 → SMARTDNS_DIRECT_DNS 空 → helper 回落 223.5.5.5
  → 修法：dns-stack-sync 在 ADG 启用 & dns_shunt=smartdns 时设 `passwall.@global[0].smartdns_direct_dns=127.0.0.1:<adg port>`，
    或改 app.sh 的 SMARTDNS_DIRECT_DNS 计算条件（无条件用 direct_dns）

### 2d. smartdns shunt 修 ADG direct（`2d77b54` 之后）
- app.sh 两处 `[ "$ENABLED_DEFAULT_ACL" = "1" ] && [ "$DNS_SHUNT" = "smartdns" ]` 的条件去掉 ENABLED_DEFAULT_ACL 限制
  → smartdns_direct_dns 空时 SMARTDNS_DIRECT_DNS=$LOCAL_DNS(=direct_dns=ADG 127.0.0.1:5553)
- VM 实测（dns_shunt=smartdns）：baidu ✓ google ✓ **doubleclick → 0.0.0.0（ADG 过滤 ✓）**；psw sets ✓
- 结论：三种 shunt（chinadns-ng / dnsmasq / smartdns）在 dns-stack-sync 现有设置（dns_redirect=0, direct_dns=ADG, default_tag=gfw）下都能配合 ADG
  · dnsmasq 需两个修：helper real-dir + dnsmasq init addnmount
  · smartdns 需 app.sh 的 SMARTDNS_DIRECT_DNS 条件修正
  · 待补：ADG 开/关 × passwall 开/关 4 组合回归 + verify-v35 + 构建

### v35 内容
- 删 95-root-shadow-fix（留配置升级密码不再被重置成 default；musl MD5 可验证）
- passwall dns_shunt 三种都兼容 ADG：dnsmasq（helper real dir + dnsmasq init addnmount）、smartdns（SMARTDNS_DIRECT_DNS 条件）、chinadns-ng（基线）
- 标签 v35-20261222 (min-tag-seq 35)

### 2e. v35 构建后 smartdns shunt 又回退的根因 & 最终修法
v35 镜像里 app.sh 补丁在（1a5585…），但 smartdns direct 组还是 223.5.5.5：
`LOCAL_DNS` 被 `smartdns_direct_dns` 空→但 app.sh 走 `get_direct_dns_mode` 返回 auto 分支（smartdns）……实测：
只有显式设置 `passwall.@global[0].smartdns_direct_dns=127.0.0.1:5553` 才生效。
→ 最终修在 dns-stack-sync：ADG 启用 & passwall 启用时
   - dns_shunt=smartdns → 设 smartdns_direct_dns=127.0.0.1:<adg_port>
   - 其它 shunt → 若 smartdns_direct_dns 是 127.0.0.1:* 就删掉（还原）
   - ADG 关闭分支也删掉 127.0.0.1:* 的 smartdns_direct_dns
VM 实测（v35 + 新 dns-stack-sync）：smartdns shunt → conf `server 127.0.0.1:5553 ... -group direct`、doubleclick→0.0.0.0 ✓；
切回 chinadns-ng → smartdns_direct_dns 清空、DNS 正常 ✓

### v35 验证结果（2026-12-22）
- 留配置升级（v34 → v35，root 设为 MD5(testpw)）→ 升级后仍 testpw 登录 ✓（shadow 保持 $1$ab12$…）
- v35 验证：verify-v32 49/0 · verify-v33 8/0 · verify-v34 9/0（路由模式）
- 三种 shunt：chinadns-ng / dnsmasq / smartdns 都 baidu+google ✓ doubleclick→0.0.0.0 ✓（dnsmasq 首次 baidu 一次超时属刚重启瞬态）
- 发布：https://github.com/Daniaode/openwrt-x86/releases/tag/v35-20261222
  ext4-combined sha256 2148507b9a8a86313e7374d7c2e88c6cec2de7f90212a5a8d9b7db55b6154e9e
- 未做：旁路模式回归（v35 时间关系）、172.16.99.78 空载优化（只采样了：AdGuardHome 每 20s ~19 ticks 是大头）

### v35 补测（2026-12-22 下午）
- **旁路模式回归（v35）**：VM 切旁路拓扑（netns mr 主路由 192.168.1.1 + br-lan .2 + 删 wan/wan6 + passwall restart）
  · verify-v34 旁路 15/0 ✓（上行类 10:1100 / src 过滤 / 无 WAN 树 / nft meter / skbedit / dst 过滤）
  · Win10 真机（网关/DNS=.2）：DNS baidu/youtube ✓；google 200 ✓；doubleclick→0.0.0.0 ✓（ADG）
  · 限速 5Mbit：下载 4.58 / 上传 4.17 Mbps ✓（先禁掉 Win10 的 172.16.99.55 网卡避免直连旁路）
  · 还原路由模式：verify-v34 8/0 ✓；Windows 回 DHCP；VM 重启后 eth1 DHCP → 172.16.99.111（新租约）✓
- **172.16.99.78 空载优化**：
  · 采样：AdGuardHome ~19 ticks/20s 最大，其后 rpcd 8、zerotier/vmtoolsd/dnsmasq/sing-box 2-3
  · 做：删掉 crontab 每分钟 `/usr/bin/adg53-watch.sh`（该脚本不存在→cron 每分钟空跑 sh）；
        AGH `cache_enabled: true`（原 false，cache_size 4MB）；`querylog.file_enabled: false`（不落盘）
  · 复测 30s：busy=488 idle=11455（2x30s 后 busy ~8%），load 0.26→0.22-0.24；AGH 不再出现在 top delta 头部
  · 备份：/root/AdGuardHome.yaml.bak-*

### v36 内容（2026-12-22 下午）
- 96-adguardhome-idle uci-defaults：AGH cache_enabled=true、querylog file_enabled=false（78 上空载优化的固件化）
- verify-v34 增加第 5 节：当前 dns_shunt 的 DNS/ADG 过滤 + 各 shunt 配置断言
- 标签 v36-20261222 (min-tag-seq 36)

### v36 验收结果
- v36 flash（留配置）→ verify-v32 49/0 · verify-v33 8/0 · verify-v34 9/0（路由模式）
- AGH uci-defaults 生效：cache_enabled: true / querylog file_enabled: false ✓
- 发布：https://github.com/Daniaode/openwrt-x86/releases/tag/v36-20261222
  ext4-combined sha256 4460388fb50db03a08dca21a1fd066801b3da04ba1b4dd05ca03bbbe260128ed

## 2026-12-23 v37：安全修复（OpenWrt 2026-12 安全公告批次）
- **GHSA-788h-w5m4-j5xv / CVE-2026-53921**（uhttpd /ubus 预认证堆破坏 → root；13 年历史，CVSS 9.8）：
  uhttpd 2025-10-03 → 2026-11-05 (`93b05e0b`, 25.12.7 同款修复)
- procd 2026-06-17 → 2026-12-14 (`e9c33ebe`)：hotplug.* 环境变量注入 root（GHSA-prm4-4v9v-r56r）、伪造 uevent（GHSA-mj72-jhc6-x82j）；删失效 riscv 补丁
- rpcd 2026-07-19 → 2026-10-04 (`d99f703e`)：session id 出现在文件名（GHSA-r2w2-q7cw-cfp2）；原版已含 symlink ACL 修复 e37ed9d8
- libubox 2026-07-21 → 2026-11-03 (`20bea2ba`)：blobmsg_format_json OOB（GHSA-r59q-rcp6-w5j2）
- odhcpd 2026-06-28 → 2026-12-20 (`666cf43f`)
- ustream-ssl 2026-03-01 → 2026-12-16 (`56be6cb4`)：证书不匹配仍发 pending data（GHSA-w2jm-pvcf-5gwp）
- 脚本化：`tools/security-bump-v37.sh`；tag v37-20261223 (min-tag-seq 37)

### v37 验收结果（2026-12-23）
- uhttpd 2026-11-05-93b05e0b-2 / procd 2026-12-14-e9c33ebe-1 / rpcd 2026-10-04-d99f703e-1 已入镜像
- /ubus 正常响应（未登录 → Access denied）；uhttpd strings 含新校验
- verify-v34 全 PASS（含 3-shunt 第 5 节）；baidu/google/doubleclick→0.0.0.0
- 发布：https://github.com/Daniaode/openwrt-x86/releases/tag/v37-20261223
  ext4-combined sha256 f3f8e42845f91e55eb7c62e6d72c99a77a29f7da9ff668c9d7c6d429973a4274
- 提交：6a4a3e4（security bumps）

## 2026-12-30 v38：passwall ACL 页面崩溃 + 在线更新修复 + 上游升级

### 1. passwall 访问控制添加报错（acl_config.lua:226）
- 根因：`acl_config.lua` 里 `TCP_PROXY_DROP_PORTS = m:get("@global_forwarding[0]", "tcp_proxy_drop_ports")` 在老配置（无该 option）时为 nil → 拼接报错（78 可复现：无 tcp_proxy_drop_ports）
- 修：6 个 global_forwarding 取值全部 `or "disable"/"80,443"/"1:65535"` 兜底（`acl_config.lua`）

### 2. 在线更新（进度条/速度不显示 + 更新失败）
- 根因 A：ghfast.top 域名已 NXDOMAIN（2026-12 起）→ 默认通道下载直接失败「DNS lookup of the download host failed」
  - 修：默认/迁移到 gh-proxy；下载失败（curl 5/6/7/22/28）自动回退直连重试；checksum manifest 下载也加直连回退
- 根因 B：GitHub release 少了 `RELEASE_SHA256SUMS` 资产（rel 脚本没上传）→ 下载完校验时 404「the checksum manifest could not be downloaded」
  - 修：给 v37 release 补上传了 RELEASE_SHA256SUMS；并会在发布脚本里加（tools）
- 进度/速度前端其实有（SPEED/PERCENT/ETA），78 实测下载中每秒刷新 ✓（1%→35%…），下载完 SHA256 校验 → STATE=VERIFIED ✓

### 3. 上游升级
- LEDE 树 0185dc581(10-26) → pull 到 326cb3300(12-30)，276 commits：kernel 6.18.58 → **6.18.71**、uhttpd 2026-11-05、procd/rpcd/libubox/odhcpd/ustream-ssl 安全版本（已在 upstream）
- 冲突处理：include/target.mk、netfilter.mk、ustream-ssl/uhttpd Makefile 取 upstream；953-shortcut-fe hack 保留；feeds update -a + sync-to-build
- 标签 v38-20261230 (min-tag-seq 38)

### v38 验收结果（2026-12-30）
- v38 刷机（留配置）→ kernel **6.18.71** ✓；verify-v32 49/0 · verify-v33 8/0 · verify-v34 9/0（路由）
- acl_config.lua nil-safe 已在镜像；在线更新 78 实测 start→DOWNLOADING（进度/速度每秒刷新）→VERIFIED ✓
- v37 release 补了 RELEASE_SHA256SUMS；v38 release 含 6 资产（5 镜像+manifest + RELEASE_SHA256SUMS）
- 发布：https://github.com/Daniaode/openwrt-x86/releases/tag/v38-20261230
  ext4-combined sha256 ad21e94807eb94fc90548e6318789d9b542fd9d6ba7963fe1942a86356f17212
- 提交：be4400c（v38 修复）+ 本 docs

## 2026-12-30 22:1x quickstart 问题根因（v39）
- 现象：升级/刷了带新版 luci (26.334) 的 v38 后，quickstart 页面无法使用；78 上（quickstart 0.18）正常（升级过）
- 根因：**镜像里打的是 quickstart 0.13.0 backend + luci-app-quickstart 0.12.10-r1**（LEDE package/custom 的老版本，资产是单 index.js 498KB 的老构建）
  · 78 上是 kiddin9 feed 的 quickstart 0.18.0-r9 + luci-app-quickstart 0.18.0-r1-r58（新前端：index.js 指 app.js/card-runtime-v1.js、istanbul... 支持新 luci）
  · v38 里的 0.12.10 前端与 luci 26.334（ucode dispatcher + lua-runtime）/新 iStore API 不兼容 → 页面挂掉
- 修：把 quickstart 0.18.0-r9 + luci-app-quickstart 0.18.0-r1-r58 从 kiddin9 feed 的 ipk 里解出来，vendor 进 repo：
  `packages/quickstart/files-root`、`packages/luci-app-quickstart/files-root`（自建 Makefile 直接 CP）
- 验证：build host 编译出 quickstart_0.18.0-9_x86_64.ipk / luci-app-quickstart_0.18.0-r1-58_x86_64.ipk ✓
- 标签 v39-20261230 (min-tag-seq 39)

## 2026-12-30 22:4x v38 重新发布（全量最新 + quickstart 0.18）
- 用户要求：所有软件升最新 + 重新发布 v38
- 操作：feeds update 到最新（luci 0ad50b4→2241e0c9、packages 6464fe8、helloworld rebase 3e29e74）；LEDE HEAD 326cb3300（kernel 6.18.71）
- 镜像会带 quickstart 0.18.0-r9 / luci-app-quickstart 0.18.0-r1-r58（vendor 进 repo）
- tag 回到 v38-20261230（沿用 release 重新上传资产）

### v38 重新发布（2026-12-31 00:xx）
- quickstart 0.18 已 vendor（0.18.0-9 / 0.18.0-r1-58），rebuild DONE
- Playwright 全页巡检（VM，51 页）发现：**/admin/services/openclash 页面 JS 抛错**
  `initTabGroup: Cannot read properties of undefined (reading 'classList')`
  根因：openclash 的模板（config_upload.htm）在 button 上写了 `data-tab`，新 luci-base (26.361) ui.js 的 tabs.init 把 `[data-tab]` 全当 pane → `menu.childNodes[selected]` 不存在 → 崩
- 修：overrides/luci-base/ui.js（luci-base 26.361 的 ui.js + 守卫：selected 越界/childNodes 不存在就 return），apply.sh 加 copy
- 复测：VM 全页 51 页巡检 **0 fail**（含 quickstart / passwall / AdGuardHome / online-update / speedlimit / multilink / logbox / ...）
- verify-v32 49/0 · v33 8/0 · v34 9/0（router）

### v38 r2 发布完成（2026-12-31 01:30）
- release id 503930960 (v38-20261230) 资产已全部替换为 r2 构建（6 资产：4 镜像+manifest+RELEASE_SHA256SUMS）
  ext4-combined sha256 4e55026193c9ac4f0f9a09d8431e248622e3818948fa53a117cc158ef53d5e5d
  manifest sha256 ad09241283485b8ed330f9e37074d1cae32707966c6a2a5da178970dea0f9360
- 全页巡检脚本位置：/root/.openclaw/workspace/fw-verify/{page-sweep.js,run.sh}
- v38 r2 验收：verify-v32 49/0、v33 8/0、v34 9/0；51 页巡检 0 fail

## 2027-01-01 v39：passwall 27.1.1 + 插件最新 + 在线更新修复 + 手动升级自愈

### 1. passwall 访问控制页崩溃（27.1.1 上游仍有）
- 根因：`acl_config.lua` 把 `@global_forwarding[0].tcp_proxy_drop_ports` 等 6 个 option 直接拼 translate → 旧配置缺项 = nil → 崩溃（78 上手动升级 27.1.1 后复现；行号 214）
- 修三层：
  a) `overrides/passwall-pkg/luci-app-passwall` 整体升级到 **27.1.1** + 6 个 option 的 `or` 兜底（重打我们 3 个本地补丁：smartdns 直连门控、helper_dnsmasq symlink→dir、init dns-stack-sync）
  b) 新增 `packages/base-files-extra/root/usr/sbin/passwall-acl-guard`（幂等补齐 6 个 forwarding option）+ uci-defaults `97-passwall-acl-guard`（立即补一次 + 在 /etc/rc.local 装 boot hook）
  c) passwall init（我们的 override）在 start/restart 前调 guard —— 今后手动 opkg 升级/重启 passwall 也会自动自愈
- 78 实测：给 @global_forwarding[0] 补 tcp_proxy_drop_ports=disable 后，acl_config/<新section> 200 无报错

### 2. passwall 插件最新（对照 Openwrt-Passwall/openwrt-passwall-packages main）
- luci-app-passwall 26.12.13 → **27.1.1**
- xray-core 26.11.9 → **26.12.31**；sing-box 1.14.10 → **1.14.13**
- geoview 0.2.6 → **0.2.9**；v2ray-geodata → Loyalsoldier **20261231/20261230**（geoip/geosite 数据）
- smartdns 47.1 → **48.5.20261230**；chinadns-ng 2025.08.09（已最新）；microsocks/hysteria/dns2socks/ipt2socks/shadowsocks*/simple-obfs/tcping/v2ray-plugin 5.57.0 均已最新

### 3. 在线更新“下载信道保存后跳回原值”
- 根因：LuCI 26.x `uci.save()` 是异步返回 Promise，`online-update.js` 里 `uci.save(); uci.apply();` 不等待 → empty changeset → reload 看到旧值
- 修：`return uci.save().then(() => uci.apply())...`（save/apply 两处：proxy 保存、keep_config 保存）
- 真机验证（Playwright）：在线更新页选 gh-proxy → 保存 → reload → 值保持
- 在线更新进度条/实时速度：上一版已修（gh-proxy 默认 + 代理失败回退直连 + RELEASE_SHA256SUMS），本轮 VM 用 UI 再验一遍

### 4. 其它
- tag v39-20270101 (min-tag-seq 39)

### v39 fixes during build
- xray-core 26.12.31 上游重构了模块注册（main/distro/all/all.go 只剩兼容占位、core/creators.go 集中注册；我们的 fork 补丁 anytls/naive/ssr/tuic… 打不上）→ **保持 26.11.9**（feed 最新）；其余插件已升
- smartdns 48.5 自带 `lib/upgrade/keep.d/smartdns`（内容相同）→ 与 base-files 里我们那份冲突 → 移除我们 base-files 的 keep.d/smartdns（改由 smartdns 包提供）

### v39 verification findings
- online-update UI "Update online" 无反应：luci 26.x createHandlerFn 把额外参数放前、DOM event 放最后
  → 我们 handler 老签名 (ev, check) 收到的是 check → ev.preventDefault 抛错 → modal 不弹
  修：handleDownload(check, ev)/handleIgnore(tag, ev)/handleUnignore(tag, ev) + ev 判空；重新编译包并在 VM 实测：
  点击 Update online → Start download → UI 进度条 0→1→52→100%，detail 显示 “2.4 MB/s · 1m 5s left”，随后 Verifying SHA256，符合要求
- verify-v32 版本断言 bump：passwall 27.1.1 / sing-box 1.14.13 (+geoview/smartdns/geoip/geosite)
- verify-v34 第 5 节 ADG 断言改稳（直查 ADG + 动态 chnlist∩过滤表 域名），不再依赖 doubleclick

### v39 发布（2027-01-01 04:3x）
- release: https://github.com/Daniaode/openwrt-x86/releases/tag/v39-20270101 (id 505803858) 6 资产
- ext4-combined sha256 665679596c2e49840a024e716da5f93648534b223cd80c8ca22ad98601cab003
- manifest sha256 80c2329e9ad5510a3ed28f455fd49fe59b5bb6a263fac969d94d4d3db01cb2a9
- README 加 v37/v38/v39 发布行
