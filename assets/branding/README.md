# VPN Splitter 品牌资源

自 1.1.1 起，应用图标使用紫色猫头鹰。喙下的蓝色分支对应「走 VPN」，橙色分支对应「直连」。图标不随会话变化，开启、关闭和异常由菜单栏状态符号区分。

![正式版应用图标](../../apps/macos/App/Assets.xcassets/AppIcon.appiconset/icon_128x128.png)
![开发版应用图标](../../apps/macos/LocalDev/Assets.xcassets/AppIcon.appiconset/icon_128x128.png)

## 源文件

| 文件 | 用途 |
| --- | --- |
| [fork-owl.png](fork-owl.png) | 1254 × 1254 原始图稿。由内置 imagegen 生成，四边满版，圆角由 macOS 处理。正式版和开发版共用这份原图 |
| [mascot-owl.webp](mascot-owl.webp) | 独立的扁平吉祥物，用于应用内图像资源。主窗口的状态插画由 SwiftUI 单独绘制 |
| [mascot-owl-macos.webp](mascot-owl-macos.webp) | 1.1.0 及更早的旧图标，仅作历史参考 |

## 重新导出

在安装了 Xcode 的 Mac 上，从仓库根目录运行以下命令。导出过程使用系统 AppKit 和 ImageIO，无需联网。

```sh
python3 tools/branding/generate_appicons.py
```

脚本从原图分别导出 16、32、128、256、512 点的 1× 和 2× PNG。正式版使用 [App 资源目录](../../apps/macos/App/Assets.xcassets/AppIcon.appiconset)。LocalDev 和独立预览使用 [LocalDev 资源目录](../../apps/macos/LocalDev/Assets.xcassets/AppIcon.appiconset)，右下角带 DEV 标记，32 像素及以下简写为 D。使用 `--include-mascot` 可同时重新生成内页的 `BrandMascot.imageset`。

修改后可用 `python3 -m unittest discover -s tests/external -p test_branding.py -v` 检查尺寸、资源索引及两套图标的区别。实际安装效果另在签名版核对。
