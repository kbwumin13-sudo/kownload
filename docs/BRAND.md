# kownload 品牌图标

kownload 采用已选定的 B 方案：白色圆角底板，搭配翡翠绿色折带构成的小写 **k**。应用与 GitHub 产品介绍使用同一图标。

<p align="center">
  <img src="brand/app-icon.png" width="160" height="160" alt="kownload B 方案：白色圆角底板与翡翠绿色折带小写 k">
</p>

| 资源 | 用途 |
| :-- | :-- |
| [app-icon.png](brand/app-icon.png) | 应用图标与 GitHub README 展示；底板以外保持透明 |
| [menubar-template.png](brand/menubar-template.png) | 菜单栏单色模板图标；透明背景，保留小写 k 的轮廓 |

2.0.0 的 macOS 状态项由 AppKit 绘制。空闲时显示下载箭头与底槽，传输时展示速度和最近四次采样，完成后短暂显示绿色对勾。模板图标仅作为兼容回退。

原始选定图稿保存在本目录 `app-icon-artwork.png`，单色图稿为 `menubar-artwork.png`。在 macOS 仓库根目录运行 `swift scripts/export-brand-icons.swift`，可用 AppKit 重新导出透明圆角 PNG、七种应用图标分辨率、ICO 与自包含 SVG。应用位图保留 B 图稿的颜色和折带质感；SVG 是嵌入该位图的展示封装。

## GitHub 主页展示资产

[浅色封面](images/kownload-hero-light.webp) 和 [深色封面](images/kownload-hero-dark.webp) 随 GitHub 主题切换。封面、动图和演示视频使用 kownload 2.0.0 的 Flutter 界面与示例任务。图中的速度不用于性能比较，网盘场景也不包含用户的真实登录数据。
