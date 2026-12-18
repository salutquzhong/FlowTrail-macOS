<p align="center">
  <img src="Assets/AppIcon.png" width="96" height="96" alt="FlowTrail Icon" />
</p>

<h1 align="center">FlowTrail for macOS</h1>

<p align="center">
  A lightweight, native, silky-smooth glowing cursor trail menu bar app for macOS.<br/>
  Pure Swift + AppKit + Metal GPU · Zero Third-Party Dependencies · Zero Invasive Permissions
</p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <a href="https://github.com/salutquzhong/FlowTrail-macOS/releases">Download Release</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="LICENSE">MIT License</a>
</p>

<p align="center">
  <img src="Assets/preview.png" alt="FlowTrail macOS Metal Ribbon Preview" width="800" />
</p>

---

## Highlights

- **Single-Pass Metal Seamless Ribbon Shader**: Renders the trail as a continuous triangle-strip ribbon + semicircular head cap, analytically computing outer glow, inner halo, crisp luminous core, and smooth sRGB gradients per pixel — **no overlapping round-cap beads, no segment seams, no banding**.
- **High-Frequency Sampling + Centripetal Catmull-Rom Splines**: Captures real cursor movement events directly, smooths out 1 px quantization jitter, and retracts uniformly by spatial arc length when idle so quick consecutive swipes always feel fluid.
- **Non-Blocking IOSurface Pipeline**: Renders with Metal into a self-managed `IOSurface` pool assigned to a `CALayer`, completely avoiding `CAMetalLayer.nextDrawable()` blocking stalls while maintaining rock-solid 60 FPS across multi-display setups and Spaces.
- **Ultra-Low Energy & Privacy First**:
  - **`0.0%`** idle CPU, **`0`** idle wakeups/s, **`~13 MB`** RAM on Apple Silicon;
  - **No** Accessibility, Input Monitoring, or Screen Recording permissions required, and **zero** network requests;
  - Automatically suspends monitoring, hides overlays, and releases power assertions on pause, screen lock, display sleep, or system sleep.

## Performance (Apple Silicon, 2x Retina)

| Metric | Measured Result |
| --- | --- |
| Idle `%CPU` / Wakeups (`IDLEW`) | **`0.0%`** / **`0 /s`** |
| Idle Energy Impact (`top POWER`) | **`0.0`** |
| Memory Footprint | **`~13 MB`** |
| Worst Frame Across 5 Rapid Gestures | **`2.75 ms`** (`16.7 ms` 60 FPS budget) |
| 300-Frame Offscreen Metal Benchmark | **`0.168 s`** (**`0.56 ms / frame`**) |

## Built-in Color Palettes

Switch anytime from the menu bar icon (persisted automatically):
`Original (Purple → Blue → Cyan)` · `Pink Blue` · `Rose Lavender` · `Emerald` · `Refined Spectrum` · `Bright Spectrum` · `Sky Spectrum`

## Installation

### Download Prebuilt Release (Apple Silicon)

1. Download `FlowTrail-v2-macOS-AppleSilicon.zip` from [Releases](https://github.com/salutquzhong/FlowTrail-macOS/releases) and unzip it.
2. Drag `FlowTrail v2.app` into `/Applications` and launch it from the menu bar.

> **Note**: Prebuilt binaries are ad-hoc signed (not Apple Developer ID notarized). On first launch, allow it in **System Settings → Privacy & Security → Open Anyway**, or run:
> ```bash
> xattr -cr "/Applications/FlowTrail v2.app"
> ```

### Build from Source

Requires macOS 12.0+ (Apple Silicon), Xcode Command Line Tools (`xcode-select --install`), and Python 3:

```bash
git clone https://github.com/salutquzhong/FlowTrail-macOS.git
cd FlowTrail-macOS
chmod +x build.sh
./build.sh
```

Built app bundle: `dist/FlowTrail v2.app`.

```bash
# Built-in verification & benchmark modes
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --self-test
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --power-test
"dist/FlowTrail v2.app/Contents/MacOS/FlowTrailV2" --benchmark
```

## License

Released under the [MIT License](LICENSE). Visual style inspired by FlowTrail for Windows, natively re-engineered from scratch for macOS with Swift, AppKit, Metal, and IOSurface.
