# VPN Splitter 品牌资源

应用图标与主窗口共用一只紫色猫头鹰。图标固定使用睁眼造型，树枝上的蓝叶对应「走 VPN」，橙叶对应「直连」。主窗口按会话状态睁眼或闭眼，菜单栏继续用单色符号显示状态。

![正式版应用图标](../../apps/macos/App/Assets.xcassets/AppIcon.appiconset/icon_128x128.png)
![开发版应用图标](../../apps/macos/LocalDev/Assets.xcassets/AppIcon.appiconset/icon_128x128.png)

## 源文件

| 文件 | 用途 |
| --- | --- |
| [PerchedOwl.swift](../../Packages/ExternalCore/Sources/ExternalPreview/PerchedOwl.swift) | 主窗口插画和图标共用的猫头鹰轮廓、五官、配色与星点。修改造型后重新导出两套图标 |
| [OwlIcon.swift](../../tools/branding/OwlIcon.swift) | 图标专用的方形构图、底色、树枝和蓝橙叶片。圆角由 macOS 处理 |
| [fork-owl.png](fork-owl.png) | 1.1.1 的旧图标原稿，仅作历史参考 |
| [mascot-owl.webp](mascot-owl.webp) | 独立的扁平吉祥物，用于旧版内页图像资源 |
| [mascot-owl-macos.webp](mascot-owl-macos.webp) | 1.1.0 及更早的旧图标，仅作历史参考 |

## 重新导出

在安装了 Xcode 的 Mac 上，从仓库根目录运行以下命令。导出过程用 SwiftUI、AppKit 和 ImageIO，读取已有的资源索引，无需联网或打包应用。

```sh
python3 tools/branding/generate_appicons.py
```

脚本分别渲染 16、32、128、256、512 点的 1× 和 2× PNG。32 像素及以下省去星点和阴影，16 像素还省去叶片。正式版使用 [App 资源目录](../../apps/macos/App/Assets.xcassets/AppIcon.appiconset)。LocalDev 和独立预览使用 [LocalDev 资源目录](../../apps/macos/LocalDev/Assets.xcassets/AppIcon.appiconset)，右下角带 DEV 标记，32 像素及以下简写为 D。使用 `--include-mascot` 可同时重新生成内页的 `BrandMascot.imageset`。

修改后可用 `python3 -m unittest discover -s tests/external -p test_branding.py -v` 检查尺寸、资源索引及两套图标的区别。实际安装效果另在签名版核对。
