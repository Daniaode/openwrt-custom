# luci-app-online-update

LuCI 在线固件更新：从固定 GitHub Release 仓库检查新版本，下载后校验 SHA256，
用户明确确认后再交给 `sysupgrade`。

## 功能

- 检查更新：读取 Release 的 manifest，与本地版本比较
- 下载并校验 SHA256（不通过则拒绝升级）
- 显示更新日志、版本号、文件大小
- 明确二次确认后才执行 `sysupgrade`

## 依赖

`luci-base`、`curl`、`ca-bundle`、`jsonfilter`、`rpcd`、`rpcd-mod-ucode`、`ucode`

## 结构

```
Makefile
root/usr/sbin/online-update                 # 后端逻辑（检查/下载/校验/升级）
root/usr/share/rpcd/ucode/luci.online-update # ubus 后端
root/etc/config/online-update               # 仓库与通道配置
root/etc/uci-defaults/90-online-update
root/etc/online-update-current              # 当前版本记录
htdocs/luci-static/resources/view/system/online-update.js
po/zh_Hans/online-update.po
tests/                                      # 校验脚本
```

## 配置

`/etc/config/online-update` 里指定 release 仓库（默认指向本项目的 x86 固件仓库），
以及是否允许预发布版本。
