# LCSources

[中文](README.md)

A LiveContainer UIAddOn that adds a redesigned Sources tab, replacing the stock source browser.

- Reads the AltStore sources you already added in LiveContainer
- Card list with icon, name, subtitle, version, date and size
- Search, per-source filter, sort by recent update or name
- Installed / update-available badges
- Detail sheet with release notes, description, detail and download links
- One-tap install/update with download progress, handed off to LC's installer
- Duplicate apps across sources are merged, keeping the newest version

## Install

1. Download `LCSources.dylib` from [Releases](../../releases)
2. Put it in `Documents/Tweaks/UIAddOns/` inside LiveContainer
3. Sign it in LC and enable it in plugin management
4. Fully quit and reopen LC; a "Sources" tab appears

Requires a LiveContainer build with the UIAddOns / Add-on system. Adding/removing sources still happens in LC's stock UI.

## Build

```sh
make
```

MIT License
