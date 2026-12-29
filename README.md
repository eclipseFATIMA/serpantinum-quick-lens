# Quick Lens

Circle-to-Search, Live Text OCR, and QR scanner for Serpantinum.

## Features

- **Circle to Search**: click the bar icon to freeze the screen and circle any region — opens Google Lens, Yandex, or Bing in a compact movable floating window (`460×700`) on the opposite side of the screen.
- **Privacy-first by default**: automatic third-party image upload is **off by default**. In the default local mode, the cropped selection is copied to your clipboard and the visual search window opens so you can paste with `Ctrl+V`. If you enable **Direct visual search upload** in settings, the cropped image is uploaded to **tmpfiles.org** (a temporary host that automatically deletes files after 60 minutes) so visual matches open immediately.
- **Local QR detection first**: circled QR codes are decoded locally with `zbarimg` before any visual search or upload runs, so QR codes are never uploaded. If `zbarimg` is not installed, automatic upload is skipped and the plugin falls back to local clipboard mode.
- **Live Text directly on screen**: double-click any word (triple-click for a line), drag across paragraphs or pull the blue handles to select multi-line text without bleeding into sidebars, then press `Ctrl+C` to copy or click **Search**.
- **Instant cancel & drag**: press `Esc` at any moment to close the overlay (and abort any in-flight search/upload) or to close the floating Lens window. Drag the floating Lens window freely by its top handle bar.
- **All Serpantinum compositors**: automatic floating, sizing, opposite-side placement, and drag-bar support for **Hyprland** (classic & Lua), **MangoWM**, **Niri**, **Sway**, and **Umbriel** — no manual window rules required.

## Controls

- **Left-click** bar icon: open Circle-to-Search overlay
- **Right-click** bar icon: open history & OCR language popup
- **Middle-click** bar icon: quick `slurp` OCR region grab
- **`Esc`** or **Right-click** in overlay: cancel and return immediately to the desktop
- **`Ctrl+C`**: copy selected Live Text

## Dependencies

- Required: `grim`, `tesseract`, `wl-copy`, `python3`, plus `magick` (ImageMagick) or `ffmpeg`
- Optional: `slurp` (for slurp mode), `zbarimg` (`zbar`, for QR codes), Chromium / Chrome / Brave (for the compact floating Lens window)
- Extra OCR languages: install system packages (e.g. `tesseract-data-rus`) or place `*.traineddata` files in `~/.local/share/tessdata/`.

## License

MIT — see [LICENSE](LICENSE).
