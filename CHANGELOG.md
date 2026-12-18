# Changelog

## v2.0.0 (2026-12-18)

Initial open-source release of **FlowTrail v2 for macOS** (Apple Silicon, macOS 12+).

### Features & Architecture
- Single-pass **Metal GPU** seamless ribbon renderer with smooth radial outer glow, inner halo, crisp bright core, and circular head cap (zero round-cap bead overlap).
- High-frequency cursor sampling with endpoint-preserving relaxation and **Centripetal Catmull-Rom** spline interpolation.
- Uniform spatial arc-length tail retraction for fluid stop-and-go and consecutive fast swipes.
- Non-blocking self-managed **IOSurface** texture pool + static click-through full-screen overlay per display (supports Spaces and full-screen apps).
- 7 built-in gradient palettes with persistent selection via `UserDefaults`.
- Zero invasive permissions (no Accessibility, Input Monitoring, or Screen Recording) and zero network requests.

### Power & Reliability
- `0.0%` idle CPU, `0` idle wakeups/s, `~13 MB` memory footprint, `~0.56 ms/frame` Metal rendering.
- Automatic sleep/lock/pause suspension and anti-App-Nap fast wake without preventing macOS idle display/system sleep.
- Built-in `--self-test`, `--power-test`, and `--benchmark` verification modes.
