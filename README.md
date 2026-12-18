<p align="center">
  <img src="Assets/AppIcon.png" width="96" height="96" alt="FlowTrail Icon" />
</p>

<h1 align="center">FlowTrail for macOS</h1>

<p align="center">
  轻量、原生、如丝般顺滑的 macOS 菜单栏鼠标发光拖尾应用<br/>
  纯 Swift + AppKit + Metal GPU 编写 · 零第三方依赖 · 零敏感权限 · 极致低能耗
</p>

<p align="center">
  <a href="README_EN.md">English</a> ·
  <a href="https://github.com/salutquzhong/FlowTrail-macOS/releases">下载 Release</a> ·
  <a href="CHANGELOG.md">更新日志</a> ·
  <a href="LICENSE">MIT License</a>
</p>

<p align="center">
  <img src="Assets/preview.png" alt="FlowTrail macOS Metal Ribbon Preview" width="800" />
</p>

---

## 为什么做 FlowTrail for macOS？

许多桌面鼠标拖尾工具要么用逐段半透明圆头描边产生明显的“串珠 / 点连线”颗粒感，要么在后台高频轮询导致 CPU 无法深睡、发烫耗电。

**FlowTrail v2** 专为 macOS Apple Silicon 原生重写：
- **单通道 Metal 连续丝带渲染**：将轨迹构建为无缝三角带与半圆头部，在片元着色器中按像素到中心线距离与弧长进度连续解析外柔光、内柔光、中央亮线与渐变色——**零接缝、零串珠、零色带**。
- **高频采样 + 向心 Catmull-Rom 样条**：直接捕获高频鼠标事件真实轨迹，经端点保持去抖与向心 Catmull-Rom 样条细分，按空间弧长均匀分配颜色、粗细与回缩速度，快速甩动与短暂停顿后再次甩动都平滑如丝。
- **无阻塞 IOSurface 渲染管线**：绕开 `CAMetalLayer.nextDrawable()` 潜在的 1 秒缓冲等待风险，通过自管 `IOSurface` 纹理池与静止全屏点击穿透窗口实现稳定 60 FPS 输出。
- **极致省电与隐私安全**：
  - 静止时 CPU 占用 **`0.0%`**，空闲唤醒 **`0 次/秒`**，内存约 **`13 MB`**；
  - **不申请**辅助功能、输入监控或屏幕录制权限，**零网络请求**；
  - 暂停、锁屏、息屏与系统休眠时自动停表、隐藏覆盖层并释放电源令牌，不影响 Mac 正常睡眠。

---

## 性能实测（Apple Silicon, 2x Retina）

| 指标 | 实测表现 |
| --- | --- |
| 静止 `%CPU` / 空闲唤醒 `IDLEW` | **`0.0%`** / **`0 次/秒`** |
| 静止能耗评分 (`top POWER`) | **`0.0`** |
| 内存占用 | **约 `13 MB`** |
| 连续快速手势最慢单帧 | **`2.75 ms`**（60 FPS 预算 `16.7 ms`） |
| 300 帧离屏 Metal 渲染基准 | **`0.168 s`**（约 **`0.56 ms / 帧`**） |

---

## 内置 7 种渐变配色

点击顶部菜单栏的鼠标星芒图标即可随时切换（自动记忆上次选择）：

| 配色名称 | 风格 |
| --- | --- |
| 原版 · 紫蓝青 | 经典电光紫 → 湛蓝 → 青蓝 |
| Pink Blue · 粉蓝 | 甜美紫粉 → 樱花粉 → 天青 |
| Rose Lavender · 玫瑰薰衣草 | 柔和玫瑰 → 薰衣草紫 → 浅雾粉 |
| Emerald · 翡翠 | 深青绿 → 翡翠绿 → 薄荷亮绿 |
| Refined Spectrum · 柔和光谱 | 低饱和度柔和彩虹渐变 |
| Bright Spectrum · 明亮光谱 | 高饱和度活力霓虹光谱 |
| Sky Spectrum · 天蓝光谱 | 霓虹渐变过渡至清透天蓝 |

---

## 安装与使用

### 方式一：直接下载成品（推荐）

1. 前往 [Releases](https://github.com/salutquzhong/FlowTrail-macOS/releases) 下载 `FlowTrail-v2-macOS-AppleSilicon.zip` 并解压；
2. 将 `FlowTrail v2.app` 拖入「应用程序（Applications）」文件夹；
3. 双击运行，应用不显示 Dock 图标，可在屏幕顶部菜单栏点击图标操作（暂停/继续、切换配色、退出）。

> **提示**：由于预编译包使用本机 ad-hoc 签名（未经 Apple Developer ID 公证），首次打开若提示「无法验证开发者」或「已损坏」，请在「系统设置 → 隐私与安全性」中点击**仍要打开**，或在终端执行：
> ```bash
> xattr -cr "/Applications/FlowTrail v2.app"
> ```

### 方式二：从源码编译

环境要求：macOS 12.0+（Apple Silicon）、已安装 Xcode Command Line Tools（`xcode-select --install`）与 Python 3。

```bash
git clone https://github.com/salutquzhong/FlowTrail-macOS.git
cd FlowTrail-macOS
chmod +x build.sh
./build.sh
```

编译产物位于 `dist/FlowTrail v2.app`，脚本会自动生成图标、进行本机临时签名并运行内置自检。

### 内置校验与性能基准

```bash
# 算法、曲线回缩与 IOSurface 像素回读自检
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --self-test

# 多轮快速手势、休眠/唤醒与电源令牌生命周期校验
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --power-test

# 300 帧 2x Retina Metal 渲染耗时基准
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --benchmark
```

---

## 目录结构

```text
FlowTrail-macOS/
├── Sources/
│   ├── main.swift       # 全部应用逻辑、Catmull-Rom 轨迹引擎、Metal 着色器与自检
│   └── make_icon.py     # 多尺寸 PNG → macOS ICNS 图标打包脚本
├── Assets/
│   ├── AppIcon.png      # 应用图标原图
│   └── preview.png      # Metal 丝带渲染效果预览图
├── build.sh             # 一键编译、签名与自动校验脚本
├── CHANGELOG.md         # 版本更新记录
├── LICENSE              # MIT 开源协议
├── README.md            # 中文说明
└── README_EN.md         # English README
```

---

## 致谢与协议

- 视觉灵感源自 Windows 平台的 FlowTrail（紫蓝青渐变与三层柔光比例），macOS 版使用 Swift / AppKit / Metal / IOSurface 完全原生重构。
- 本项目基于 [MIT License](LICENSE) 开源，欢迎 Star、Issue 与 PR！
