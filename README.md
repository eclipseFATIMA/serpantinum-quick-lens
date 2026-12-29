# Quick Lens

Circle-to-Search, Live Text OCR, and QR scanner for Serpantinum.

## Features

- **1-click Circle to Search**: click the bar icon to freeze the screen and circle any object, image, or artwork — Google Lens opens in a compact movable floating mini-window (`460×700`) on the **opposite side** of the screen from your selection.
- **Live Text directly on screen**: double-click any word (triple-click for a line), drag across paragraphs or pull the blue teardrop handles to select multi-line text without bleeding into sidebars, then press `Ctrl+C` to copy or click **Search**.
- **QR code detection**: circling a QR code decodes it automatically and copies it to the clipboard with a one-click Open button.
- **Instant exit & drag**: press `Esc` anywhere (both in the overlay and inside the Google Lens window) to close immediately, or drag the floating Lens window freely by its top handle bar.
- **Works out of the box on all Serpantinum compositors**: automatic floating, sizing, opposite-side placement, and drag-bar support for **Hyprland** (classic & Lua), **MangoWM**, **Niri**, **Sway**, and **Umbriel** — no manual window rules required.

## Controls

- **Left-click** bar icon: open Circle-to-Search overlay
- **Right-click** bar icon: open history & OCR language popup
- **Middle-click** bar icon: quick `slurp` OCR region grab
- **`Esc`** or **Right-click** in overlay: return immediately to the desktop
- **`Ctrl+C`**: copy selected Live Text

## Dependencies

- Required: `grim`, `tesseract`, `wl-copy`, `python3`, plus `magick` (ImageMagick) or `ffmpeg`
- Optional: `slurp` (for slurp mode), `zbarimg` (`zbar`, for QR codes), Chromium / Chrome / Brave (for the compact floating Lens window)
- Extra OCR languages: install system packages (e.g. `tesseract-data-rus`) or place `*.traineddata` files in `~/.local/share/tessdata/`.
