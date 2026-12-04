# 下次发版必须确认的改动

发版（打 tag / 传 release 资产）前逐条核对，全部勾上再发。

## 待办

- [ ] 镜像包含 AdGuardHome 的四项修复（见下），并在新版本上跑
      `sh tools/verify-v24.sh 7` 全绿
- [ ] release 说明里写明：DNS 重定向补齐 IPv6 与 TCP
- [ ] 确认 `v24-20261202` 的旧镜像不再被引用（它不含这些修复）

## 来源

`v24-20261202` 镜像是 2026-12-04 构建的，之后才补的 AdGuardHome 改动，
只存在于源码与构建树，镜像资产里没有。用那个镜像重刷会让 DNS 重定向
退回「仅 IPv4 + 仅 UDP」，IPv6 客户端 DNS 直接不可用。

## 四项修复

1. `overrides/adguardhome/etc/init.d/AdGuardHome`
   - `tcp_server` 从 uci 读取，缺省 `1`。上游写死 `0`，导致 TCP/53 从不重定向。
2. 同文件 `lan_devs()`
   - 只对 firewall `lan` zone 内接口的地址下规则。上游遍历全机地址，
     把 PPPoE 委派前缀也写进 v6 规则。
3. 同文件 `flush_rules()`
   - 重建前按「dport 53 + 本服务端口」清空旧规则，前缀或端口变化不留死规则。
4. `packages/base-files-extra/93-adguardhome-unify`
   - `bind_hosts: ["::"]` 双栈（原来只绑 IPv4，v6 的 53 打到没人监听的端口）；
   - 写 `AdGuardHome.AdGuardHome.tcp_server=1`；
   - 因 wan zone `input=ACCEPT`，加 `Block-ADG-WAN`（wan → tcp/udp 3000,5553 DROP）。

## 验收标准

| 路径 | 期望 |
| --- | --- |
| IPv4 UDP 53 | 被拦截域名返回 `0.0.0.0` |
| IPv4 TCP 53 | 同上 |
| IPv6 UDP 53 | 同上 |
| IPv6 TCP 53 | 同上 |
| 正常域名 | 四条路径均正常解析 |
| `ip6tables -t nat -S` | 不含 WAN 前缀 |
| 服务重启 / fw4 reload | 规则条数不叠加 |
