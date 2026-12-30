# LCSources

[English](README.en.md)

LiveContainer UIAddOn：一个重新设计的软件源浏览页签，替代原生源界面。

- 读取你在 LiveContainer 里已添加的 AltStore 源，不用重复添加
- 卡片式列表：图标、名称、简介、版本、日期、大小
- 搜索、按源筛选、按最近更新/名称排序
- 已安装 / 可更新徽标
- 点开看详情：更新说明、简介、详情链接、下载地址
- 一键安装/更新（下载带进度，交给 LC 原生安装流程）
- 同一应用在多个源里只显示最新版本

## 安装

1. 从 [Releases](../../releases) 下载 `LCSources.dylib`
2. 放到 LiveContainer 的 `Documents/Tweaks/UIAddOns/`
3. 在 LC 里签名并在插件管理中启用
4. 彻底退出 LC 后重新打开，底部会出现「源」页签

需要支持 UIAddOns / Add-on 系统的 LiveContainer 版本。源的添加/删除仍在 LC 原生界面操作，本插件只负责浏览和安装。

## 构建

```sh
make
```

MIT License
