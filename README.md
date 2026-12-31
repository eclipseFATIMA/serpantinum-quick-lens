# Quick Lens

Circle-to-Search, Live Text OCR, and QR scanner for Serpantinum.

## Features

- **Circle to Search**: click the bar icon to freeze the screen and circle any region — opens Google Lens, Yandex, or Bing in a compact movable floating window (`460×700`) on the opposite side of the screen.
- **Open in browser tab (optional)**: enable **Open in browser tab** in settings to automatically detect whether a browser window is already open (across Hyprland, MangoWM, Niri, Sway, and Umbriel) and open search results in a new tab instead of a separate floating window. For Google Lens, a one-shot token-protected `127.0.0.1` submitter lets your browser submit the cropped image directly with its own session (zero third-party hosting and zero `Ctrl+V`). Falls back to the floating window when no browser is running.
- **Privacy-first by default**: automatic third-party image upload is **off by default**. In the default local mode, the cropped image is passed locally over loopback (`127.0.0.1` with a per-launch random token) into the floating Chromium visual search window and submitted directly to Google Lens, Yandex, or Bing — no manual `Ctrl+V` and no third-party image host needed. On non-Chromium fallback (`xdg-open`), the crop is copied to your clipboard for `Ctrl+V`. If you enable **Temporary auto-upload (`tmpfiles.org`)** in settings, non-QR crops are uploaded to **tmpfiles.org** (auto-deleted after 60 minutes) and opened via URL instead.
- **Local QR detection first**: circled QR codes are decoded locally with `zbarimg` before any visual search or upload runs, so QR codes are never uploaded. If `zbarimg` is not installed, automatic upload is skipped and the plugin falls back to local clipboard mode.
- **Live Text & one-click inline translation**: double-click any word (triple-click for a line), drag across paragraphs or pull the blue handles to select multi-line text without bleeding into sidebars, then press `Ctrl+C` to copy, click **Translate** to translate right inside the overlay (without opening a browser), or click **Search**. Inline translation sends only the selected text to `translate.googleapis.com` (with `api.mymemory.translated.net` as a fallback) when you explicitly click **Translate** and requires the `network` permission.
- **Instant cancel & drag**: press `Esc` at any moment to close the overlay (and abort any in-flight search/upload) or to close the floating Lens window. Drag the floating Lens window freely by its top handle bar.
- **Global shortcut recorder**: assign any key or combination (e.g. `Super+Shift+S`, `Alt+Space`, `F9`) directly in **Settings → Plugins → Quick Lens** — resolves symlinks, saves a `.bak` backup before editing, writes a single marked bind entry to your active compositor's keybind config (**MangoWM**, **Hyprland** Lua/conf, **Niri**, **Sway**, or **Umbriel**), and reloads it live. **Before removing the plugin**, click the clear (`×`) button next to the recorded shortcut so the entry is cleanly removed from your compositor config.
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
