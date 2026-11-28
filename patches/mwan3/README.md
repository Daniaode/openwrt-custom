# patches

## mwan3/0001-last-resort-default.patch

**问题**：mwan3 的 `last_resort` 默认值是 `unreachable`。当所有 WAN 的跟踪都失败时，
mwan3 会给流量打上 `0x3e00` 标记，并加一条 `ip rule ... unreachable`，
**整条 WAN 直接黑洞**——即使默认路由还在、链路本身没断。

典型触发：ISP 或网关屏蔽了 ICMP 跟踪目标，mwan3track 全部超时 → 判 offline → 全断网。
表现为设备自己 `ping` 任何外网地址都不通，但 `ip neigh` 显示网关 REACHABLE。

**修复**：把默认值改成 `default`，跟踪全失败时回落到主路由表（`32766: lookup main`），
即「按系统默认路由走」，而不是直接丢包。

**套用**：

```sh
cd feeds/packages/net/mwan3
patch -p1 < /path/to/openwrt-custom/patches/mwan3/0001-last-resort-default.patch
```

或者不改源码，直接给接口加配置（同样有效，且升级 mwan3 不丢）：

```sh
uci set mwan3.wan.last_resort='default'
uci commit mwan3
/etc/init.d/mwan3 restart
```

**建议同时**把跟踪目标换成国内可达地址（默认已是 223.5.5.5 / 119.29.29.29 / 180.76.76.76 / 1.2.4.8）：

```sh
uci set mwan3.wan.track_ip='223.5.5.5'
uci add_list mwan3.wan.track_ip='119.29.29.29'
uci add_list mwan3.wan.track_ip='223.6.6.6'
uci set mwan3.wan.reliability='2'
uci commit mwan3
```
