#!/usr/bin/env python3
"""Backend for Serpantinum Quick Lens.

Handles screen capture (grim), Live Text word layout clustering (tesseract),
local QR decoding (zbarimg), optional 60-minute expiring uploads (tmpfiles.org),
and multi-WM floating window placement & drag handling for Hyprland, MangoWM,
Niri, Sway, and Umbriel.
"""

import argparse
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid

LENS_APP_ID_PREFIXES = (
    "chrome-lens.google.com",
    "chrome-www.google.com__search",
    "chrome-www.bing.com__images",
    "chrome-yandex.",
)

LENS_WIN_W = 460
LENS_WIN_H = 700


def out_json(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def read_png_size(path):
    with open(path, "rb") as f:
        header = f.read(24)
    if len(header) < 24 or header[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Not a valid PNG file")
    return struct.unpack(">II", header[16:24])


def _discover_system_tessdata_dir():
    """Detect system tessdata path across Arch, Debian, Fedora, openSUSE, and NixOS."""
    tess = shutil.which("tesseract")
    if tess:
        try:
            res = subprocess.run(
                [tess, "--list-langs"],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=5,
            )
            first = (res.stdout or "").splitlines()[0] if (res.stdout or "").splitlines() else ""
            m = re.search(r'"([^"]+)"', first)
            if m and os.path.isdir(m.group(1)):
                return m.group(1)
        except Exception:
            pass
    for candidate in (
        "/usr/share/tessdata",
        "/usr/share/tesseract-ocr/5/tessdata",
        "/usr/share/tesseract-ocr/4.00/tessdata",
        "/usr/share/tesseract/tessdata",
    ):
        if os.path.isdir(candidate):
            return candidate
    return ""


def get_tessdata_dir(cache_dir=""):
    """Build a merged tessdata dir inside plugin.cacheDir when user ~/.local/share/tessdata exists.

    Never writes symlinks into ~/.local/share/tessdata so removing the plugin leaves no leftovers.
    """
    user_dir = os.path.expanduser("~/.local/share/tessdata")
    if not os.path.isdir(user_dir):
        return ""
    try:
        user_files = [f for f in os.listdir(user_dir) if f.endswith(".traineddata")]
    except OSError:
        return ""
    if not user_files or not cache_dir:
        return ""

    merged = os.path.join(cache_dir, "tessdata")
    try:
        os.makedirs(merged, exist_ok=True)
    except OSError:
        return ""

    sys_dir = _discover_system_tessdata_dir()
    if sys_dir and os.path.isdir(sys_dir):
        try:
            for name in os.listdir(sys_dir):
                if name.endswith(".traineddata") or name in ("configs", "tessconfigs"):
                    dst = os.path.join(merged, name)
                    if not os.path.lexists(dst):
                        try:
                            os.symlink(os.path.join(sys_dir, name), dst)
                        except OSError:
                            pass
        except OSError:
            pass

    for name in user_files:
        dst = os.path.join(merged, name)
        src = os.path.join(user_dir, name)
        if not os.path.lexists(dst):
            try:
                os.symlink(src, dst)
            except OSError:
                pass
    return merged


def tess_extra_args(cache_dir=""):
    d = get_tessdata_dir(cache_dir)
    return ["--tessdata-dir", d] if d else []


def list_tesseract_langs(cache_dir=""):
    tess = shutil.which("tesseract")
    if not tess:
        return []
    try:
        res = subprocess.run(
            [tess, "--list-langs"] + tess_extra_args(cache_dir),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=5,
        )
        langs = []
        for line in (res.stdout or "").splitlines():
            s = line.strip()
            if not s or s.startswith("List of") or " " in s or s == "osd":
                continue
            langs.append(s)
        return langs
    except Exception:
        return []


def resolve_tess_lang(lang, cache_dir=""):
    installed = list_tesseract_langs(cache_dir)
    req_parts = [p.strip() for p in str(lang or "eng").split("+") if p.strip()]
    if installed:
        valid = [p for p in req_parts if p in installed]
        return "+".join(valid) if valid else installed[0]
    return "+".join(req_parts) if req_parts else "eng"


def cmd_langs(cache_dir=""):
    langs = list_tesseract_langs(cache_dir)
    combos = list(langs)
    if "eng" in langs and "rus" in langs and "eng+rus" not in combos:
        combos.insert(0, "eng+rus")
    out_json({
        "ok": True,
        "languages": combos if combos else ["eng"],
        "hasGrim": shutil.which("grim") is not None,
        "hasSlurp": shutil.which("slurp") is not None,
        "hasTesseract": shutil.which("tesseract") is not None,
        "hasZbar": shutil.which("zbarimg") is not None,
        "hasMagick": shutil.which("magick") is not None,
        "hasWlCopy": shutil.which("wl-copy") is not None,
    })
    return 0


def cmd_freeze(out_dir, outputs):
    grim = shutil.which("grim")
    if not grim:
        out_json({"ok": False, "code": "no_grim", "error": "grim is not installed."})
        return 1
    os.makedirs(out_dir, exist_ok=True)
    files = {}
    if outputs:
        for name in outputs:
            safe = re.sub(r"[^A-Za-z0-9_.-]", "_", name)
            dst = os.path.join(out_dir, f"freeze_{safe}.png")
            res = subprocess.run(
                [grim, "-o", name, "-l", "0", dst],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
                text=True,
                timeout=8,
            )
            if res.returncode == 0 and os.path.exists(dst):
                files[name] = dst
    if not files:
        dst = os.path.join(out_dir, "freeze_all.png")
        res = subprocess.run(
            [grim, "-l", "0", dst],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=8,
        )
        if res.returncode != 0 or not os.path.exists(dst):
            out_json({"ok": False, "code": "grim_failed", "error": (res.stderr or "Could not capture screen.").strip()})
            return 1
        files["__all__"] = dst
    out_json({"ok": True, "files": files})
    return 0


def _cluster_words_layout(raw_words, img_w, img_h):
    """Cluster OCR word boxes into clean visual lines and paragraphs in reading order."""
    if not raw_words:
        return []

    by_y = sorted(raw_words, key=lambda w: (w["top"] + w["h"] * 0.5, w["left"]))
    bands = []
    for w in by_y:
        wt, wb = w["top"], w["top"] + w["h"]
        wcy = wt + w["h"] * 0.5
        best_band = None
        best_score = -1.0
        for b in bands:
            min_h = max(1.0, min(w["h"], b["avg_h"]))
            max_h = max(w["h"], b["avg_h"], 1.0)
            if max_h > 2.9 * min_h:
                continue
            ov = min(wb, b["bottom"]) - max(wt, b["top"])
            if ov >= 0.35 * min_h and abs(wcy - b["cy"]) <= 0.65 * max_h:
                score = ov / min_h - abs(wcy - b["cy"]) / max_h
                if score > best_score:
                    best_score = score
                    best_band = b
        if best_band is None:
            bands.append({
                "words": [w],
                "top": wt,
                "bottom": wb,
                "cy": wcy,
                "avg_h": float(w["h"]),
            })
        else:
            best_band["words"].append(w)
            n = len(best_band["words"])
            best_band["top"] = min(best_band["top"], wt)
            best_band["bottom"] = max(best_band["bottom"], wb)
            best_band["avg_h"] = (best_band["avg_h"] * (n - 1) + w["h"]) / n
            best_band["cy"] = (best_band["cy"] * (n - 1) + wcy) / n

    lines = []
    for b in bands:
        ws = sorted(b["words"], key=lambda w: w["left"])
        hs = sorted(w["h"] for w in ws)
        med_h = max(10.0, min(float(hs[len(hs) // 2]), 24.0))
        col_gap_thresh = max(2.85 * med_h, 36.0)
        cur = [ws[0]]
        for w in ws[1:]:
            prev = cur[-1]
            gap = w["left"] - (prev["left"] + prev["w"])
            if gap > col_gap_thresh:
                lines.append(cur)
                cur = [w]
            else:
                cur.append(w)
        lines.append(cur)

    line_objs = []
    for ws in lines:
        left = min(w["left"] for w in ws)
        right = max(w["left"] + w["w"] for w in ws)
        top = min(w["top"] for w in ws)
        bottom = max(w["top"] + w["h"] for w in ws)
        avg_h = sum(w["h"] for w in ws) / len(ws)
        line_objs.append({
            "words": ws,
            "left": left,
            "right": right,
            "top": top,
            "bottom": bottom,
            "h": max(avg_h, bottom - top),
        })

    line_objs.sort(key=lambda ln: (ln["top"], ln["left"]))
    paras = []
    for ln in line_objs:
        best_p = None
        best_gap = 1e9
        ln_w = max(1.0, float(ln["right"] - ln["left"]))
        for p in paras:
            last = p["lines"][-1]
            vgap = ln["top"] - last["bottom"]
            ref_h = max(8.0, min(max(ln["h"], last["h"]), 28.0))
            min_h = max(1.0, min(ln["h"], last["h"]))
            if max(ln["h"], last["h"]) > 2.2 * min_h:
                continue
            if vgap < -0.30 * ref_h or vgap > max(2.2 * ref_h, 22.0):
                continue
            p_w = max(1.0, float(p["right"] - p["left"]))
            h_ov = min(ln["right"], p["right"]) - max(ln["left"], p["left"])
            if h_ov <= 0 or (h_ov / min(ln_w, p_w)) < 0.25:
                continue
            if ln["left"] < p["left"] - max(6.0 * ref_h, 80.0) and (ln["right"] - ln["left"]) < p_w * 0.6:
                continue
            if vgap < best_gap:
                best_gap = vgap
                best_p = p
        if best_p is None:
            paras.append({
                "lines": [ln],
                "left": ln["left"],
                "right": ln["right"],
                "top": ln["top"],
                "bottom": ln["bottom"],
            })
        else:
            best_p["lines"].append(ln)
            best_p["left"] = min(best_p["left"], ln["left"])
            best_p["right"] = max(best_p["right"], ln["right"])
            best_p["bottom"] = max(best_p["bottom"], ln["bottom"])

    paras.sort(key=lambda p: (p["top"], p["left"]))
    out = []
    word_id = 0
    global_line_idx = 0
    for p_idx, p in enumerate(paras):
        p["lines"].sort(key=lambda ln: (ln["top"], ln["left"]))
        for ln in p["lines"]:
            for w in ln["words"]:
                out.append({
                    "id": word_id,
                    "rx": round(w["left"] / img_w, 5),
                    "ry": round(w["top"] / img_h, 5),
                    "rw": round(w["w"] / img_w, 5),
                    "rh": round(w["h"] / img_h, 5),
                    "text": w["text"],
                    "block": str(p_idx),
                    "line": f"{p_idx}_{global_line_idx}",
                    "paraIdx": p_idx,
                    "lineIdx": global_line_idx,
                })
                word_id += 1
            global_line_idx += 1
    return out


def cmd_words(src_png, lang, cache_dir=""):
    tess = shutil.which("tesseract")
    if not tess or not os.path.exists(src_png):
        out_json({"ok": True, "words": []})
        return 0
    try:
        img_w, img_h = read_png_size(src_png)
        if img_w <= 0 or img_h <= 0:
            out_json({"ok": True, "words": []})
            return 0
    except Exception:
        out_json({"ok": True, "words": []})
        return 0

    use_lang = resolve_tess_lang(lang, cache_dir)
    try:
        res = subprocess.run(
            [tess, src_png, "stdout"] + tess_extra_args(cache_dir) + ["-l", use_lang, "--psm", "3", "tsv"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=15,
        )
    except Exception:
        out_json({"ok": True, "words": []})
        return 0

    raw_words = []
    for line in (res.stdout or "").splitlines()[1:]:
        cols = line.split("\t")
        if len(cols) < 12:
            continue
        txt = cols[11].strip()
        if not txt:
            continue
        try:
            conf = float(cols[10])
            left = int(cols[6])
            top = int(cols[7])
            w = int(cols[8])
            h = int(cols[9])
        except ValueError:
            continue
        if conf < 20 or w < 2 or h < 5:
            continue
        if w > img_w * 0.72 or h > img_h * 0.12:
            continue
        if len(txt) == 1 and w > h * 3.2:
            continue
        has_alnum = any(c.isalnum() for c in txt)
        if not has_alnum and (conf < 45 or len(txt) > 3):
            continue
        raw_words.append({
            "left": left,
            "top": top,
            "w": w,
            "h": h,
            "text": txt,
        })

    words = _cluster_words_layout(raw_words, img_w, img_h)
    out_json({"ok": True, "words": words})
    return 0


def crop_image(src_png, rx, ry, rw, rh, dst_path, upscale_for_ocr=False, max_dim=0, quality=84):
    img_w, img_h = read_png_size(src_png)
    px = max(0, min(img_w - 1, int(round(rx * img_w))))
    py = max(0, min(img_h - 1, int(round(ry * img_h))))
    pw = max(1, min(img_w - px, int(round(rw * img_w))))
    ph = max(1, min(img_h - py, int(round(rh * img_h))))

    os.makedirs(os.path.dirname(os.path.abspath(dst_path)), exist_ok=True)

    magick = shutil.which("magick")
    if magick:
        cmd = [magick, src_png, "-crop", f"{pw}x{ph}+{px}+{py}", "+repage"]
        if upscale_for_ocr and (pw < 600 or ph < 200):
            cmd += ["-resize", "200%", "-sharpen", "0x1"]
        elif max_dim > 0:
            cmd += ["-resize", f"{max_dim}x{max_dim}>", "-quality", str(quality)]
        cmd.append(dst_path)
        res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=8)
        if res.returncode == 0 and os.path.exists(dst_path):
            return True, ""

    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        vf = f"crop={pw}:{ph}:{px}:{py}"
        if upscale_for_ocr and (pw < 600 or ph < 200):
            vf += ",scale=iw*2:ih*2:flags=lanczos"
        elif max_dim > 0 and max(pw, ph) > max_dim:
            vf += f",scale='min({max_dim},iw)':'min({max_dim},ih)':force_original_aspect_ratio=decrease"
        res = subprocess.run(
            [ffmpeg, "-y", "-loglevel", "error", "-i", src_png, "-vf", vf, dst_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=8,
        )
        if res.returncode == 0 and os.path.exists(dst_path):
            return True, ""

    return False, "magick or ffmpeg is required to crop images."


def run_ocr(img_path, lang, cache_dir=""):
    tess = shutil.which("tesseract")
    if not tess:
        return ""
    use_lang = resolve_tess_lang(lang, cache_dir)
    try:
        res = subprocess.run(
            [tess, img_path, "stdout"] + tess_extra_args(cache_dir) + ["-l", use_lang, "--psm", "6"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
        )
        if res.returncode != 0:
            return ""
        lines = [ln.rstrip() for ln in (res.stdout or "").splitlines()]
        text = "\n".join(lines).strip()
        non_ws = [c for c in text if not c.isspace()]
        alnum = [c for c in non_ws if c.isalnum()]
        if len(alnum) < 2 or (non_ws and (len(alnum) / len(non_ws)) < 0.45):
            return ""
        return text
    except Exception:
        return ""


def run_qr(img_path):
    zbar = shutil.which("zbarimg")
    if not zbar:
        return ""
    try:
        res = subprocess.run(
            [zbar, "--raw", "--quiet", img_path],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        )
        return (res.stdout or "").strip()
    except Exception:
        return ""


def upload_tmpfiles_60m(img_path):
    """Upload cropped image to tmpfiles.org (automatically deleted after 60 minutes).

    Only called when the user explicitly enabled visualUpload AND after local QR scan found nothing.
    """
    with open(img_path, "rb") as f:
        img_bytes = f.read()
    b = "----QLTMP" + uuid.uuid4().hex
    body = (
        f"--{b}\r\n"
        f'Content-Disposition: form-data; name="file"; filename="image.jpg"\r\n'
        f"Content-Type: image/jpeg\r\n\r\n"
    ).encode("utf-8") + img_bytes + f"\r\n--{b}--\r\n".encode("utf-8")

    req = urllib.request.Request(
        "https://tmpfiles.org/api/v1/upload",
        data=body,
        headers={
            "Content-Type": f"multipart/form-data; boundary={b}",
            "User-Agent": "SerpantinumQuickLens/1.0",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            info = json.loads(resp.read().decode("utf-8", errors="ignore"))
        page_url = str((info.get("data") or {}).get("url") or "").strip()
        if not page_url.startswith(("http://", "https://")):
            return ""
        # Resolve signed direct download URL from the tmpfiles.org page
        req2 = urllib.request.Request(page_url, headers={"User-Agent": "SerpantinumQuickLens/1.0"})
        with urllib.request.urlopen(req2, timeout=8) as resp2:
            html = resp2.read().decode("utf-8", errors="ignore")
        m = re.search(r"https?://tmpfiles\.org/dl/[^\"'<>\s]+", html)
        if m:
            return m.group(0)
        return page_url.replace("tmpfiles.org/", "tmpfiles.org/dl/", 1)
    except Exception:
        return ""


def copy_image_to_clipboard(img_path):
    wl_copy = shutil.which("wl-copy")
    if not wl_copy or not os.path.exists(img_path):
        return False
    try:
        with open(img_path, "rb") as f:
            data = f.read()
        mime = "image/png" if img_path.lower().endswith(".png") else "image/jpeg"
        proc = subprocess.Popen(
            [wl_copy, "--type", mime],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        assert proc.stdin is not None
        proc.stdin.write(data)
        proc.stdin.close()
        return True
    except Exception:
        return False


# --- Multi-WM adapters for all 5 Serpantinum compositors ---

def detect_compositor():
    desktop = (
        os.environ.get("XDG_CURRENT_DESKTOP", "")
        + " "
        + os.environ.get("XDG_SESSION_DESKTOP", "")
    ).lower()
    if os.environ.get("NIRI_SOCKET") or "niri" in desktop:
        return "niri"
    if os.environ.get("MANGO_INSTANCE_SIGNATURE") or "mango" in desktop:
        return "mango"
    if os.environ.get("UMBRIEL_SOCKET") or "umbriel" in desktop:
        return "umbriel"
    if os.environ.get("SWAYSOCK") or "sway" in desktop:
        return "sway"
    if os.environ.get("HYPRLAND_INSTANCE_SIGNATURE") or "hyprland" in desktop:
        return "hyprland"
    return "unknown"


def _is_lens_app_id(app_id):
    s = str(app_id or "").lower()
    return any(s.startswith(p) for p in LENS_APP_ID_PREFIXES)


_BROWSER_APP_TOKENS = (
    "firefox",
    "librewolf",
    "waterfox",
    "floorp",
    "zen-browser",
    "zen_browser",
    "zen",
    "chromium",
    "google-chrome",
    "brave-browser",
    "brave",
    "vivaldi",
    "microsoft-edge",
    "opera",
    "epiphany",
    "falkon",
    "qutebrowser",
    "thorium",
    "helium",
    "mullvad-browser",
    "yandex-browser",
)


def _is_browser_app_id(app_id):
    s = str(app_id or "").strip().lower()
    if not s or _is_lens_app_id(s):
        return False
    # Exact or token-boundary match so unrelated apps (e.g. "frozen") don't falsely match "zen"
    for tok in _BROWSER_APP_TOKENS:
        if s == tok:
            return True
        if tok == "zen":
            if s in ("zen", "zen-alpha", "zen-twilight", "zen-beta", "app.zen_browser.zen"):
                return True
            continue
        if tok in s:
            return True
    return False


def _walk_sway_app_ids(node, out_list):
    if not isinstance(node, dict):
        return
    app_id = node.get("app_id") or ((node.get("window_properties") or {}).get("class")) or ""
    if app_id:
        out_list.append(str(app_id))
    for key in ("nodes", "floating_nodes"):
        for child in node.get(key) or []:
            _walk_sway_app_ids(child, out_list)


def wm_has_browser_window(wm):
    """Return True if the user currently has a desktop browser window open (excluding Quick Lens)."""
    app_ids = []
    if wm == "mango":
        data = _run_json(["mmsg", "get", "all-clients"])
        for c in (data or {}).get("clients") or []:
            if c.get("appid"):
                app_ids.append(str(c["appid"]))
    elif wm == "hyprland":
        clients = _run_json(["hyprctl", "clients", "-j"])
        for c in (clients or []) if isinstance(clients, list) else []:
            cls = c.get("class") or c.get("initialClass") or ""
            if cls:
                app_ids.append(str(cls))
    elif wm == "niri":
        wins = _run_json(["niri", "msg", "-j", "windows"])
        for w in (wins or []) if isinstance(wins, list) else []:
            if w.get("app_id"):
                app_ids.append(str(w["app_id"]))
    elif wm == "sway":
        tree = _run_json(["swaymsg", "-t", "get_tree", "-r"])
        _walk_sway_app_ids(tree, app_ids)
    elif wm == "umbriel":
        wins = _run_json(["umbriel", "windows", "--json"])
        for w in (wins or []) if isinstance(wins, list) else []:
            if w.get("app_id"):
                app_ids.append(str(w["app_id"]))

    if app_ids:
        return any(_is_browser_app_id(a) for a in app_ids)

    # Fallback for unknown WMs: inspect /proc for running browser binaries (ignoring our lens-profile)
    if wm == "unknown":
        try:
            for entry in os.listdir("/proc"):
                if not entry.isdigit():
                    continue
                try:
                    with open(f"/proc/{entry}/comm", "r", encoding="utf-8", errors="ignore") as f:
                        comm = f.read().strip().lower()
                    if not _is_browser_app_id(comm):
                        continue
                    with open(f"/proc/{entry}/cmdline", "rb") as f:
                        cmdline = f.read().decode("utf-8", errors="ignore")
                    if "lens-profile" in cmdline or "--type=" in cmdline:
                        continue
                    return True
                except OSError:
                    continue
        except OSError:
            pass
    return False


def _run_json(cmd, timeout=2.0):
    if not cmd or not shutil.which(cmd[0]):
        return None
    try:
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=timeout)
        if res.returncode != 0 or not res.stdout:
            return None
        return json.loads(res.stdout)
    except Exception:
        return None


def _run_ok(cmd, timeout=2.0):
    if not cmd or not shutil.which(cmd[0]):
        return False, ""
    try:
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=timeout)
        return res.returncode == 0, (res.stdout or "").strip()
    except Exception:
        return False, ""


def _hypr_dispatch(lua_cmd, classic_cmd):
    if classic_cmd:
        ok, out = _run_ok(["hyprctl", "dispatch"] + classic_cmd)
        if ok and out.lower() == "ok":
            return True
    if lua_cmd:
        ok, out = _run_ok(["hyprctl", "dispatch", lua_cmd])
        if ok and out.lower() == "ok":
            return True
    return False


def _walk_sway_tree(node, out_list):
    if not isinstance(node, dict):
        return
    app_id = node.get("app_id") or (node.get("window_properties") or {}).get("instance") or ""
    if node.get("pid") and _is_lens_app_id(app_id):
        rect = node.get("rect") or {}
        out_list.append({
            "id": str(node.get("id")),
            "app_id": app_id,
            "floating": str(node.get("type") or "") == "floating_con" or "floating" in str(node.get("floating") or ""),
            "focused": bool(node.get("focused")),
            "x": int(rect.get("x", 0)),
            "y": int(rect.get("y", 0)),
            "w": int(rect.get("width", LENS_WIN_W)),
            "h": int(rect.get("height", LENS_WIN_H)),
        })
    for key in ("nodes", "floating_nodes"):
        for child in node.get(key) or []:
            _walk_sway_tree(child, out_list)


def wm_list_lens_windows(wm):
    out = []
    if wm == "mango":
        data = _run_json(["mmsg", "get", "all-clients"])
        for c in (data or {}).get("clients") or []:
            if _is_lens_app_id(c.get("appid")) and c.get("id") is not None:
                out.append({
                    "id": str(c["id"]),
                    "app_id": str(c.get("appid") or ""),
                    "floating": bool(c.get("is_floating")),
                    "focused": bool(c.get("is_focused")),
                    "x": int(c.get("x", 0)),
                    "y": int(c.get("y", 0)),
                    "w": int(c.get("width", LENS_WIN_W)),
                    "h": int(c.get("height", LENS_WIN_H)),
                })
    elif wm == "hyprland":
        clients = _run_json(["hyprctl", "clients", "-j"])
        for c in (clients or []) if isinstance(clients, list) else []:
            cls = c.get("class") or c.get("initialClass") or ""
            addr = c.get("address") or ""
            if _is_lens_app_id(cls) and addr:
                at = c.get("at") or [0, 0]
                sz = c.get("size") or [LENS_WIN_W, LENS_WIN_H]
                out.append({
                    "id": str(addr),
                    "app_id": str(cls),
                    "floating": bool(c.get("floating")),
                    "focused": bool(c.get("focusHistoryID") == 0),
                    "x": int(at[0]) if len(at) >= 2 else 0,
                    "y": int(at[1]) if len(at) >= 2 else 0,
                    "w": int(sz[0]) if len(sz) >= 2 else LENS_WIN_W,
                    "h": int(sz[1]) if len(sz) >= 2 else LENS_WIN_H,
                })
    elif wm == "niri":
        wins = _run_json(["niri", "msg", "-j", "windows"])
        for w in (wins or []) if isinstance(wins, list) else []:
            if _is_lens_app_id(w.get("app_id")) and w.get("id") is not None:
                lay = w.get("layout") or {}
                sz = lay.get("window_size") or [LENS_WIN_W, LENS_WIN_H]
                out.append({
                    "id": str(w["id"]),
                    "app_id": str(w.get("app_id") or ""),
                    "floating": bool(w.get("is_floating")),
                    "focused": bool(w.get("is_focused")),
                    "x": 0,
                    "y": 0,
                    "w": int(sz[0]) if len(sz) >= 2 else LENS_WIN_W,
                    "h": int(sz[1]) if len(sz) >= 2 else LENS_WIN_H,
                })
    elif wm == "sway":
        tree = _run_json(["swaymsg", "-t", "get_tree", "-r"])
        _walk_sway_tree(tree, out)
    elif wm == "umbriel":
        wins = _run_json(["umbriel", "windows", "--json"])
        for w in (wins or []) if isinstance(wins, list) else []:
            if _is_lens_app_id(w.get("app_id")) and w.get("id") is not None:
                out.append({
                    "id": str(w["id"]),
                    "app_id": str(w.get("app_id") or ""),
                    "floating": bool(w.get("floating") or w.get("is_floating")),
                    "focused": bool(w.get("active") or w.get("focused")),
                    "x": int(w.get("x", 0)),
                    "y": int(w.get("y", 0)),
                    "w": int(w.get("width", LENS_WIN_W)),
                    "h": int(w.get("height", LENS_WIN_H)),
                })
    return out


def wm_get_monitor_rect(wm, screen_name=""):
    if wm == "mango":
        data = _run_json(["mmsg", "get", "all-monitors"])
        mons = (data or {}).get("monitors") or []
        mon = next((m for m in mons if screen_name and str(m.get("name") or "") == screen_name), None)
        if mon is None:
            mon = next((m for m in mons if m.get("active")), mons[0] if mons else None)
        if mon:
            return int(mon.get("x", 0)), int(mon.get("y", 0)), int(mon.get("width", 1920)), int(mon.get("height", 1080))
    elif wm == "hyprland":
        mons = _run_json(["hyprctl", "monitors", "-j"])
        if isinstance(mons, list) and mons:
            mon = next((m for m in mons if screen_name and str(m.get("name") or "") == screen_name), None)
            if mon is None:
                mon = next((m for m in mons if m.get("focused")), mons[0])
            scale = float(mon.get("scale") or 1.0) or 1.0
            pw, ph = float(mon.get("width", 1920)), float(mon.get("height", 1080))
            if int(mon.get("transform", 0)) in (1, 3, 5, 7):
                pw, ph = ph, pw
            return int(mon.get("x", 0)), int(mon.get("y", 0)), int(round(pw / scale)), int(round(ph / scale))
    elif wm == "niri":
        if screen_name:
            outs = _run_json(["niri", "msg", "-j", "outputs"])
            if isinstance(outs, dict) and screen_name in outs:
                lg = (outs[screen_name] or {}).get("logical") or {}
                if lg:
                    return int(lg.get("x", 0)), int(lg.get("y", 0)), int(lg.get("width", 1920)), int(lg.get("height", 1080))
        foc = _run_json(["niri", "msg", "-j", "focused-output"])
        lg = (foc or {}).get("logical") or {}
        if lg:
            return int(lg.get("x", 0)), int(lg.get("y", 0)), int(lg.get("width", 1920)), int(lg.get("height", 1080))
    elif wm == "sway":
        outs = _run_json(["swaymsg", "-t", "get_outputs", "-r"])
        if isinstance(outs, list) and outs:
            active = [o for o in outs if o.get("active")]
            mon = next((o for o in active if screen_name and str(o.get("name") or "") == screen_name), None)
            if mon is None:
                mon = next((o for o in active if o.get("focused")), active[0] if active else outs[0])
            r = mon.get("rect") or {}
            return int(r.get("x", 0)), int(r.get("y", 0)), int(r.get("width", 1920)), int(r.get("height", 1080))
    elif wm == "umbriel":
        outs = _run_json(["umbriel", "outputs", "--json"])
        if isinstance(outs, list) and outs:
            mon = next((o for o in outs if screen_name and str(o.get("name") or "") == screen_name), None)
            if mon is None:
                mon = next((o for o in outs if o.get("focused") or o.get("active")), outs[0])
            scale = float(mon.get("scale") or 1.0) or 1.0
            mw = int(mon.get("logical_width") or round(float(mon.get("width", 1920)) / scale))
            mh = int(mon.get("logical_height") or round(float(mon.get("height", 1080)) / scale))
            return int(mon.get("x", 0)), int(mon.get("y", 0)), mw, mh
    return None


def wm_place_lens_window(wm, win, tx, ty, tw=LENS_WIN_W, th=LENS_WIN_H):
    wid = str(win["id"])
    if wm == "mango":
        mmsg = shutil.which("mmsg")
        if not mmsg:
            return
        if not win.get("floating"):
            _run_ok([mmsg, "dispatch", "togglefloating", f"client,{wid}"])
        if abs(int(win.get("w", tw)) - tw) > 20 or abs(int(win.get("h", th)) - th) > 20:
            _run_ok([mmsg, "dispatch", f"resizewin,{tw},{th}", f"client,{wid}"])
        _run_ok([mmsg, "dispatch", f"movewin,{tx},{ty}", f"client,{wid}"])
    elif wm == "hyprland":
        addr = wid if wid.startswith("address:") else f"address:{wid}"
        if not win.get("floating"):
            _hypr_dispatch(
                f'hl.dsp.window.float({{ action = "float", window = "{addr}" }})',
                ["setfloating", addr],
            ) or _hypr_dispatch(
                f'hl.dsp.window.float({{ action = "toggle", window = "{addr}" }})',
                ["togglefloating", addr],
            )
        _hypr_dispatch(
            f'hl.dsp.window.resize({{ x = {tw}, y = {th}, window = "{addr}" }})',
            ["resizewindowpixel", f"exact {tw} {th},{addr}"],
        )
        _hypr_dispatch(
            f'hl.dsp.window.move({{ x = {tx}, y = {ty}, window = "{addr}" }})',
            ["movewindowpixel", f"exact {tx} {ty},{addr}"],
        )
        _hypr_dispatch(f'hl.dsp.focus({{ window = "{addr}" }})', ["focuswindow", addr])
    elif wm == "niri":
        niri = shutil.which("niri")
        if not niri:
            return
        if not win.get("floating"):
            _run_ok([niri, "msg", "action", "move-window-to-floating", "--id", wid])
        _run_ok([niri, "msg", "action", "set-window-width", "--id", wid, str(tw)])
        _run_ok([niri, "msg", "action", "set-window-height", "--id", wid, str(th)])
        _run_ok([niri, "msg", "action", "move-floating-window", "--id", wid, "-x", str(tx), "-y", str(ty)])
        _run_ok([niri, "msg", "action", "focus-window", "--id", wid])
    elif wm == "sway":
        swaymsg = shutil.which("swaymsg")
        if not swaymsg:
            return
        cmd_str = (
            f"[con_id={wid}] floating enable, border none, "
            f"resize set width {tw} px height {th} px, "
            f"move position {tx} px {ty} px, focus"
        )
        _run_ok([swaymsg, cmd_str])
    elif wm == "umbriel":
        umbriel = shutil.which("umbriel")
        if not umbriel:
            return
        if not win.get("focused"):
            _run_ok([umbriel, "msg", "window-focus", wid])
        if not win.get("floating"):
            _run_ok([umbriel, "msg", "window-toggle-floating"])


def wm_drag_mode(wm):
    if wm == "mango" and shutil.which("mmsg"):
        return "native"
    if wm == "hyprland" and shutil.which("hyprctl"):
        return "delta"
    if wm == "sway" and shutil.which("swaymsg"):
        return "delta"
    if wm == "niri" and shutil.which("niri"):
        return "delta"
    return "none"


def wm_start_native_drag(wm, cid):
    if wm == "mango":
        mmsg = shutil.which("mmsg")
        if not mmsg:
            return
        fc = _run_json([mmsg, "get", "focusing-client"])
        if fc and _is_lens_app_id(fc.get("appid")) and fc.get("id") is not None:
            cid = str(fc["id"])
        cmd = [mmsg, "dispatch", "moveresize,curmove"]
        if cid:
            cmd.append(f"client,{cid}")
        subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def wm_step_delta_drag(wm, state, dx, dy):
    wid = state.get("cid")
    if not wid:
        wins = wm_list_lens_windows(wm)
        if not wins:
            return
        w0 = next((w for w in wins if w.get("focused")), wins[-1])
        wid = w0["id"]
        state["cid"] = wid
        state["x"] = w0["x"]
        state["y"] = w0["y"]

    dx_i = int(round(dx))
    dy_i = int(round(dy))
    if dx_i == 0 and dy_i == 0:
        return

    if wm == "hyprland":
        addr = wid if wid.startswith("address:") else f"address:{wid}"
        _hypr_dispatch(
            f'hl.dsp.window.move({{ x = {dx_i}, y = {dy_i}, relative = true, window = "{addr}" }})',
            ["movewindowpixel", f"{dx_i} {dy_i},{addr}"],
        )
    elif wm == "sway":
        state["x"] = int(state.get("x", 0)) + dx_i
        state["y"] = int(state.get("y", 0)) + dy_i
        _run_ok(["swaymsg", f"[con_id={wid}] move position {state['x']} px {state['y']} px"])
    elif wm == "niri":
        state["x"] = max(0, int(state.get("x", 0)) + dx_i)
        state["y"] = max(0, int(state.get("y", 0)) + dy_i)
        _run_ok(["niri", "msg", "action", "move-floating-window", "--id", wid, "-x", str(state["x"]), "-y", str(state["y"])])


def _kill_previous_helper(pid_file):
    if not pid_file or not os.path.exists(pid_file):
        return
    try:
        pid = int(open(pid_file).read().strip())
        cmdline_path = f"/proc/{pid}/cmdline"
        if os.path.exists(cmdline_path):
            cmd = open(cmdline_path, "rb").read().decode("utf-8", errors="ignore")
            if "lens-helper" in cmd:
                os.kill(pid, signal.SIGTERM)
    except Exception:
        pass
    try:
        os.remove(pid_file)
    except OSError:
        pass


def _stage_runtime_extension(profile_dir):
    src_ext = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lens_ext")
    if not os.path.isdir(src_ext):
        return ""
    if not profile_dir:
        return src_ext

    # Content-hash the extension files into the staged directory name so Chromium
    # never serves a stale MV3 Service Worker from ScriptCache after plugin updates.
    h = hashlib.sha256()
    files_to_copy = ("manifest.json", "background.js", "content.js")
    for fname in files_to_copy:
        sp = os.path.join(src_ext, fname)
        if os.path.exists(sp):
            h.update(fname.encode("utf-8"))
            with open(sp, "rb") as f:
                h.update(f.read())
    tag = h.hexdigest()[:8]
    dst_name = f"lens_ext_rt_{tag}"
    dst_ext = os.path.join(profile_dir, dst_name)
    os.makedirs(dst_ext, exist_ok=True)
    for fname in files_to_copy:
        sp = os.path.join(src_ext, fname)
        if os.path.exists(sp):
            shutil.copy2(sp, os.path.join(dst_ext, fname))

    # Clean up older staged extension directories from previous plugin versions
    try:
        for entry in os.listdir(profile_dir):
            if (entry == "lens_ext_rt" or entry.startswith("lens_ext_rt_")) and entry != dst_name:
                old_path = os.path.join(profile_dir, entry)
                if os.path.isdir(old_path):
                    shutil.rmtree(old_path, ignore_errors=True)
    except OSError:
        pass
    return dst_ext


def _start_lens_helper(ext_dir, profile_dir, wm, sel_cx, screen_name, existing_ids, image_path=""):
    if not ext_dir:
        return
    if wm == "unknown" and not image_path:
        return
    pid_file = os.path.join(profile_dir, "helper.pid") if profile_dir else ""
    _kill_previous_helper(pid_file)

    cmd = [
        sys.executable,
        os.path.abspath(__file__),
        "lens-helper",
        "--wm", wm,
        "--ext-dir", ext_dir,
        "--sel-cx", str(sel_cx),
        "--screen", str(screen_name or ""),
        "--existing-ids", ",".join(str(i) for i in existing_ids),
    ]
    if pid_file:
        cmd += ["--pid-file", pid_file]
    if image_path and os.path.exists(image_path):
        cmd += ["--image-path", image_path]

    try:
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            text=True,
            start_new_session=True,
        )
        if proc.stdout is not None:
            proc.stdout.readline()
            proc.stdout.close()
    except Exception:
        pass


def cmd_lens_helper(args):
    wm = str(args.wm or detect_compositor())
    if args.pid_file:
        try:
            os.makedirs(os.path.dirname(os.path.abspath(args.pid_file)), exist_ok=True)
            with open(args.pid_file, "w") as f:
                f.write(str(os.getpid()))
        except OSError:
            pass

    token = uuid.uuid4().hex
    drag_mode = wm_drag_mode(wm)
    existing = {p.strip() for p in str(args.existing_ids or "").split(",") if p.strip()}
    state = {"cid": None, "x": 0, "y": 0}
    drag_lock = threading.Lock()
    img_lock = threading.Lock()

    # Read cropped image into RAM before signaling READY so the caller can remove temp files immediately
    pending_img = {"bytes": None, "mime": "image/jpeg", "id": "", "expires": 0.0}
    if args.image_path and os.path.exists(args.image_path):
        try:
            with open(args.image_path, "rb") as f:
                raw_img = f.read()
            if raw_img:
                pending_img["bytes"] = raw_img
                pending_img["mime"] = "image/png" if args.image_path.lower().endswith(".png") else "image/jpeg"
                pending_img["id"] = uuid.uuid4().hex
                pending_img["expires"] = time.monotonic() + 25.0
        except OSError:
            pass

    class DragHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *a):
            pass

        def do_GET(self):
            if self.headers.get("X-Token") != token:
                self.send_response(403)
                self.end_headers()
                return
            if self.path == "/pending-image":
                with img_lock:
                    data = pending_img["bytes"]
                    mime = pending_img["mime"]
                    img_id = pending_img["id"]
                    if data is not None and time.monotonic() > pending_img["expires"]:
                        pending_img["bytes"] = None
                        data = None
                if not data:
                    self.send_response(204)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("X-Image-Id", img_id)
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)
                return
            self.send_response(404)
            self.end_headers()

        def do_POST(self):
            if self.headers.get("X-Token") != token:
                self.send_response(403)
                self.end_headers()
                return
            if self.path == "/clear-pending-image":
                with img_lock:
                    pending_img["bytes"] = None
                self.send_response(200)
                self.end_headers()
                return
            if self.path == "/drag":
                wm_start_native_drag(wm, state.get("cid"))
                self.send_response(200)
                self.end_headers()
                return
            if self.path == "/drag-step":
                length = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(min(length, 1024)) if length > 0 else b"{}"
                try:
                    payload = json.loads(raw.decode("utf-8", errors="ignore"))
                    dx = float(payload.get("dx", 0))
                    dy = float(payload.get("dy", 0))
                except Exception:
                    dx, dy = 0.0, 0.0
                with drag_lock:
                    wm_step_delta_drag(wm, state, dx, dy)
                self.send_response(200)
                self.end_headers()
                return
            self.send_response(404)
            self.end_headers()

    server = ThreadingHTTPServer(("127.0.0.1", 0), DragHandler)
    port = server.server_address[1]

    try:
        os.makedirs(args.ext_dir, exist_ok=True)
        with open(os.path.join(args.ext_dir, "bridge.json"), "w") as f:
            json.dump({
                "port": port,
                "token": token,
                "dragMode": drag_mode,
                "wm": wm,
                "hasPendingImage": pending_img["bytes"] is not None,
                "imageId": pending_img["id"],
            }, f)
    except OSError:
        pass

    try:
        sys.stdout.write("READY\n")
        sys.stdout.flush()
        sys.stdout.close()
    except Exception:
        pass

    def _compute_target_pos(win_w, win_h):
        rect = wm_get_monitor_rect(wm, args.screen)
        if rect is None:
            return None
        mx, my, mw, mh = rect
        tw = min(win_w, max(360, mw - 48))
        th = min(win_h, max(440, mh - 76))
        margin_x = 28
        top_bar_safe = 48

        if 0.0 <= args.sel_cx < 0.5:
            tx = mx + mw - tw - margin_x
        elif args.sel_cx >= 0.5:
            tx = mx + margin_x
        else:
            tx = mx + (mw - tw) // 2

        ty = my + max(top_bar_safe, (mh - th) // 2 + 12)
        tx = max(mx + 8, min(mx + mw - tw - 8, tx))
        ty = max(my + top_bar_safe, min(my + mh - th - 8, ty))
        return tx, ty, tw, th

    def _position_and_watch():
        if wm != "unknown":
            new_win = None
            for _ in range(180):
                wins = wm_list_lens_windows(wm)
                for w in wins:
                    if w["id"] not in existing:
                        new_win = w
                        break
                if new_win is not None:
                    break
                time.sleep(0.04)

            if new_win is not None:
                state["cid"] = new_win["id"]
                pos = _compute_target_pos(LENS_WIN_W, LENS_WIN_H)
                if pos is not None:
                    tx, ty, tw, th = pos
                    wm_place_lens_window(wm, new_win, tx, ty, tw, th)
                    state["x"] = tx
                    state["y"] = ty
                    time.sleep(0.26)
                    for w2 in wm_list_lens_windows(wm):
                        if w2["id"] == new_win["id"]:
                            if (not w2.get("floating")) or (wm != "niri" and (abs(w2["x"] - tx) > 20 or abs(w2["y"] - ty) > 20)):
                                wm_place_lens_window(wm, w2, tx, ty, tw, th)
                            break

            deadline = time.monotonic() + 900.0
            while time.monotonic() < deadline:
                time.sleep(2.0)
                if not wm_list_lens_windows(wm):
                    break
        else:
            # Unknown WM: keep helper alive only long enough for the extension to pull the pending image
            deadline = time.monotonic() + 30.0
            while time.monotonic() < deadline:
                time.sleep(0.5)
                with img_lock:
                    if pending_img["bytes"] is None:
                        break
        server.shutdown()

    t = threading.Thread(target=_position_and_watch, daemon=True)
    t.start()
    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        server.server_close()
        if args.pid_file:
            try:
                if os.path.exists(args.pid_file) and open(args.pid_file).read().strip() == str(os.getpid()):
                    os.remove(args.pid_file)
            except OSError:
                pass
    return 0


def open_floating_app_window(url, profile_dir="", sel_cx=-1.0, screen_name="", image_path="", prefer_tab=False):
    if not (url.startswith("http://") or url.startswith("https://")):
        return False, ""
    wm = detect_compositor()

    if prefer_tab and wm_has_browser_window(wm):
        xdg = shutil.which("xdg-open")
        if xdg:
            try:
                subprocess.Popen([xdg, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                return True, "tab"
            except Exception:
                pass

    if profile_dir:
        os.makedirs(profile_dir, exist_ok=True)
    ext_dir = _stage_runtime_extension(profile_dir)

    chromium_exe = None
    for browser in (
        "chromium",
        "google-chrome-stable",
        "google-chrome",
        "brave",
        "vivaldi-stable",
        "microsoft-edge-stable",
    ):
        exe = shutil.which(browser)
        if exe:
            chromium_exe = exe
            break

    if chromium_exe:
        existing_ids = [w["id"] for w in wm_list_lens_windows(wm)] if wm != "unknown" else []
        _start_lens_helper(ext_dir, profile_dir, wm, sel_cx, screen_name, existing_ids, image_path=image_path)
        try:
            cmd = [
                chromium_exe,
                "--no-first-run",
                "--no-default-browser-check",
                "--force-dark-mode",
                "--ozone-platform-hint=auto",
                "--disable-features=OverscrollHistoryNavigation",
                f"--window-size={LENS_WIN_W},{LENS_WIN_H}",
            ]
            if profile_dir:
                cmd.append(f"--user-data-dir={profile_dir}")
            if ext_dir and os.path.isdir(ext_dir):
                cmd.append(f"--load-extension={ext_dir}")
            cmd.append(f"--app={url}")
            subprocess.Popen(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return True, "chromium"
        except Exception:
            pass

    xdg = shutil.which("xdg-open")
    if xdg:
        try:
            subprocess.Popen([xdg, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            return True, "xdg"
        except Exception:
            pass
    return False, ""


def _read_image_dims(data):
    """Return (w, h) from PNG or JPEG header bytes, or (0, 0)."""
    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n":
        w, h = struct.unpack(">II", data[16:24])
        return int(w), int(h)
    if len(data) >= 12 and data[:2] == b"\xff\xd8":
        i = 2
        n = len(data)
        while i + 9 < n:
            if data[i] != 0xFF:
                break
            marker = data[i + 1]
            if marker in (0xC0, 0xC1, 0xC2):
                h, w = struct.unpack(">HH", data[i + 5:i + 9])
                return int(w), int(h)
            if marker in (0xD8, 0xD9, 0x01) or (0xD0 <= marker <= 0xD7):
                i += 2
                continue
            seg_len = struct.unpack(">H", data[i + 2:i + 4])[0]
            if seg_len < 2:
                break
            i += 2 + seg_len
    return 0, 0


def cmd_lens_tab_submit(args):
    """One-shot 127.0.0.1 server that lets the user's real browser tab POST the
    cropped image directly to Google Lens with the browser's own session cookies."""
    if not args.image_path or not os.path.exists(args.image_path):
        return 1
    try:
        with open(args.image_path, "rb") as f:
            raw = f.read()
    except OSError:
        return 1
    if not raw:
        return 1

    is_png = raw[:8] == b"\x89PNG\r\n\x1a\n"
    mime = "image/png" if is_png else "image/jpeg"
    fname = "image.png" if is_png else "image.jpg"
    w, h = _read_image_dims(raw)
    hl = "ru" if str(args.hl or "en").lower().startswith("ru") else "en"
    action_url = f"https://lens.google.com/v3/upload?hl={hl}"
    token = uuid.uuid4().hex
    state = {"bytes": raw, "served": False}
    lock = threading.Lock()

    label = "Поиск в Google Lens…" if hl == "ru" else "Searching with Google Lens…"
    dim_input = (
        f'<input type="hidden" name="processed_image_dimensions" value="{w},{h}" />'
        if (w > 0 and h > 0)
        else ""
    )
    html_bytes = f"""<!DOCTYPE html>
<html lang="{hl}">
<head>
<meta charset="utf-8" />
<meta name="referrer" content="no-referrer" />
<title>Quick Lens</title>
<style>
  html, body {{
    margin: 0; height: 100%; background: #1e1e2e; color: #cdd6f4;
    font-family: system-ui, -apple-system, sans-serif;
    display: flex; align-items: center; justify-content: center;
  }}
  .box {{ display: flex; align-items: center; gap: 12px; font-size: 15px; font-weight: 600; }}
  .spin {{
    width: 18px; height: 18px; border-radius: 50%;
    border: 2.5px solid rgba(137,180,250,0.28); border-top-color: #89b4fa;
    animation: sp 0.75s linear infinite;
  }}
  @keyframes sp {{ to {{ transform: rotate(360deg); }} }}
</style>
</head>
<body>
  <div class="box"><div class="spin"></div><span>{label}</span></div>
  <form id="qlForm" method="POST" enctype="multipart/form-data" action="{action_url}" style="display:none">
    <input id="qlFile" type="file" name="encoded_image" />
    {dim_input}
  </form>
  <script>
  (async function() {{
    try {{
      const res = await fetch("/image?t={token}", {{ cache: "no-store" }});
      if (!res.ok) throw new Error("HTTP " + res.status);
      const blob = await res.blob();
      const dt = new DataTransfer();
      dt.items.add(new File([blob], "{fname}", {{ type: "{mime}" }}));
      document.getElementById("qlFile").files = dt.files;
      document.getElementById("qlForm").submit();
    }} catch (e) {{
      window.location.replace("https://lens.google.com/?hl={hl}");
    }}
  }})();
  </script>
</body>
</html>
""".encode("utf-8")

    class TabSubmitHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *a):
            pass

        def _valid_token(self):
            parsed = urllib.parse.urlsplit(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            got = (qs.get("t") or [""])[0]
            return hmac.compare_digest(got, token), parsed.path

        def do_GET(self):
            ok_tok, path = self._valid_token()
            if not ok_tok:
                self.send_response(403)
                self.end_headers()
                return
            if path == "/go":
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(html_bytes)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(html_bytes)
                return
            if path == "/image":
                with lock:
                    data = state["bytes"]
                    state["bytes"] = None
                    state["served"] = True
                if not data:
                    self.send_response(410)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)
                return
            self.send_response(404)
            self.end_headers()

    server = ThreadingHTTPServer(("127.0.0.1", 0), TabSubmitHandler)
    port = server.server_address[1]
    url = f"http://127.0.0.1:{port}/go?t={token}"

    try:
        sys.stdout.write(url + "\n")
        sys.stdout.flush()
        sys.stdout.close()
    except Exception:
        pass

    def _watchdog():
        deadline = time.monotonic() + 25.0
        while time.monotonic() < deadline:
            with lock:
                if state["served"]:
                    time.sleep(1.5)
                    break
            time.sleep(0.2)
        server.shutdown()

    threading.Thread(target=_watchdog, daemon=True).start()
    try:
        server.serve_forever(poll_interval=0.25)
    finally:
        server.server_close()
    return 0


def open_google_lens_via_browser_tab(image_path, hl="en"):
    """Launch a short-lived local submitter and open it in a new tab of the running browser."""
    xdg = shutil.which("xdg-open")
    if not xdg or not image_path or not os.path.exists(image_path):
        return False, ""
    try:
        proc = subprocess.Popen(
            [
                sys.executable,
                os.path.abspath(__file__),
                "lens-tab-submit",
                "--image-path", image_path,
                "--hl", str(hl or "en"),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            text=True,
            start_new_session=True,
        )
        local_url = ""
        if proc.stdout is not None:
            local_url = proc.stdout.readline().strip()
            proc.stdout.close()
        if local_url.startswith("http://127.0.0.1:"):
            subprocess.Popen(
                [xdg, local_url],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return True, local_url
    except Exception:
        pass
    return False, ""


def _visual_search_url(engine, hl, img_url=""):
    if img_url:
        enc = urllib.parse.quote(img_url, safe="")
        if engine == "yandex":
            return f"https://yandex.com/images/search?rpt=imageview&url={enc}"
        if engine == "bing":
            return f"https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:{enc}"
        return f"https://lens.google.com/uploadbyurl?url={enc}&hl={hl}"
    return {
        "yandex": "https://yandex.com/images/",
        "bing": "https://www.bing.com/visualsearch",
    }.get(engine, f"https://lens.google.com/?hl={hl}")


def cmd_lens_popup(args):
    """Crop selection -> ALWAYS decode QR locally first -> optional 60m tmpfiles.org upload or local clipboard."""
    if not args.source or not os.path.exists(args.source):
        out_json({"ok": False, "code": "no_source", "error": "Frozen capture image not found."})
        return 1

    with tempfile.TemporaryDirectory(prefix="serp-lens-") as tmp_dir:
        crop_jpg = os.path.join(tmp_dir, "q.jpg")
        crop_png = os.path.join(tmp_dir, "q.png")
        ok, err = crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_jpg, max_dim=800, quality=80)
        if not ok:
            out_json({"ok": False, "code": "crop_failed", "error": err})
            return 1

        # Step 1: Check QR code locally FIRST — never upload a circled QR code!
        # Also refuse auto-upload if zbarimg is missing, so QR codes can never be uploaded unchecked.
        has_zbar = shutil.which("zbarimg") is not None
        qr_text = run_qr(crop_jpg) if has_zbar else ""
        if qr_text:
            out_json({
                "ok": True,
                "kind": "qr",
                "qrText": qr_text,
                "url": qr_text if qr_text.startswith(("http://", "https://")) else "",
            })
            return 0

        # Step 2: Only if zbarimg confirmed NO QR code, open visual search.
        # When "Open in browser tab" is enabled and a browser is already open:
        # - for Google Lens, POST directly to lens.google.com/v3/upload to get the exact results URL
        #   so the browser tab opens straight onto the visual search results (zero Ctrl+V, zero third-party host!).
        hl = "ru" if str(args.hl).lower().startswith("ru") else "en"
        wm = detect_compositor()
        use_existing_tab = bool(args.prefer_tab) and wm_has_browser_window(wm)
        sel_cx = args.sel_cx if args.sel_cx >= 0.0 else (args.rx + args.rw * 0.5)

        img_url = upload_tmpfiles_60m(crop_jpg) if (args.allow_upload and has_zbar) else ""
        if img_url:
            target_url = _visual_search_url(args.engine, hl, img_url)
            open_floating_app_window(
                target_url,
                args.profile_dir,
                sel_cx=sel_cx,
                screen_name=args.screen,
                prefer_tab=use_existing_tab,
            )
            method = "upload"
        elif use_existing_tab and args.engine == "lens":
            ok_tab, _ = open_google_lens_via_browser_tab(crop_jpg, hl=hl)
            if ok_tab:
                target_url = _visual_search_url(args.engine, hl, "")
                method = "direct_tab"
            else:
                copied = False
                if args.allow_clipboard:
                    crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_png)
                    copied = copy_image_to_clipboard(crop_png if os.path.exists(crop_png) else crop_jpg)
                target_url = _visual_search_url(args.engine, hl, "")
                open_floating_app_window(
                    target_url,
                    args.profile_dir,
                    sel_cx=sel_cx,
                    screen_name=args.screen,
                    prefer_tab=True,
                )
                method = "clipboard" if copied else "browser"
        else:
            copied = False
            if args.allow_clipboard:
                crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_png)
                copied = copy_image_to_clipboard(crop_png if os.path.exists(crop_png) else crop_jpg)
            target_url = _visual_search_url(args.engine, hl, "")
            _, browser_kind = open_floating_app_window(
                target_url,
                args.profile_dir,
                sel_cx=sel_cx,
                screen_name=args.screen,
                image_path=crop_jpg,
                prefer_tab=use_existing_tab,
            )
            if browser_kind == "chromium":
                method = "local_auto"
            else:
                method = "clipboard" if copied else "browser"

        out_json({"ok": True, "kind": "visual", "url": target_url, "method": method})
        return 0


def cmd_ocr_crop(args):
    """Fast crop + upscaled tesseract OCR or local QR scan with explicit missing-tool codes."""
    if not args.source or not os.path.exists(args.source):
        out_json({"ok": False, "code": "no_source", "error": "Frozen capture image not found."})
        return 1
    if args.mode == "qr" and not shutil.which("zbarimg"):
        out_json({"ok": False, "code": "no_zbar", "error": "zbarimg (zbar) is not installed."})
        return 1
    if args.mode in ("ocr", "search_text") and not shutil.which("tesseract"):
        out_json({"ok": False, "code": "no_tesseract", "error": "tesseract is not installed."})
        return 1

    with tempfile.TemporaryDirectory(prefix="serp-lens-") as tmp_dir:
        crop_png = os.path.join(tmp_dir, "ocr.png")
        ok, err = crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_png, upscale_for_ocr=True)
        if not ok:
            out_json({"ok": False, "code": "crop_failed", "error": err})
            return 1
        if args.mode == "qr":
            val = run_qr(crop_png)
            if not val:
                out_json({"ok": False, "code": "no_qr", "error": "No QR code found in the selected area."})
                return 1
            out_json({"ok": True, "kind": "qr", "text": val})
            return 0
        txt = run_ocr(crop_png, args.lang, args.cache_dir)
        if not txt:
            qval = run_qr(crop_png)
            if qval:
                out_json({"ok": True, "kind": "qr", "text": qval})
                return 0
            out_json({"ok": False, "code": "empty_ocr", "error": "No text found in the selected area."})
            return 1
        out_json({"ok": True, "kind": args.mode, "text": txt})
        return 0


def cmd_open_app(url, profile_dir="", sel_cx=-1.0, screen_name="", prefer_tab=False):
    ok, _ = open_floating_app_window(url, profile_dir, sel_cx=sel_cx, screen_name=screen_name, prefer_tab=prefer_tab)
    out_json({"ok": ok})
    return 0 if ok else 1


def cmd_cleanup(cache_dir, paths):
    if not cache_dir:
        return 0
    base = os.path.realpath(cache_dir)
    for p in paths:
        if not p:
            continue
        rp = os.path.realpath(p)
        if rp.startswith(base + os.sep) and os.path.isfile(rp):
            try:
                os.remove(rp)
            except OSError:
                pass
    return 0


def _pick_auto_target_lang(text, ui_lang):
    cyr = sum(1 for c in text if "\u0400" <= c <= "\u04FF")
    lat = sum(1 for c in text if ("a" <= c.lower() <= "z"))
    ui = str(ui_lang or "en").lower()
    if ui.startswith("ru"):
        return "en" if (cyr > 0 and cyr >= lat) else "ru"
    if ui.startswith("uk"):
        return "en" if (cyr > 0 and cyr >= lat) else "uk"
    return "en" if (lat == 0 or cyr > lat) else "ru"


def _google_translate(text, target_lang):
    data = urllib.parse.urlencode({"q": text}).encode("utf-8")
    tl = urllib.parse.quote(target_lang, safe="-")
    url = f"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl={tl}&dt=t"
    req = urllib.request.Request(
        url,
        data=data,
        headers={
            "User-Agent": "SerpantinumQuickLens/1.0",
            "Content-Type": "application/x-www-form-urlencoded; charset=utf-8",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=8) as resp:
        payload = json.loads(resp.read().decode("utf-8", errors="ignore"))
    segs = payload[0] if isinstance(payload, list) and len(payload) > 0 and isinstance(payload[0], list) else []
    translated = "".join(str(seg[0]) for seg in segs if isinstance(seg, list) and len(seg) > 0 and seg[0])
    src_lang = str(payload[2]) if isinstance(payload, list) and len(payload) > 2 and payload[2] else ""
    return translated.strip(), src_lang.lower()


def _mymemory_translate(text, src_lang, target_lang):
    pair = f"{src_lang or 'autodetect'}|{target_lang}"
    qs = urllib.parse.urlencode({"q": text[:500], "langpair": pair})
    req = urllib.request.Request(
        f"https://api.mymemory.translated.net/get?{qs}",
        headers={"User-Agent": "SerpantinumQuickLens/1.0"},
    )
    with urllib.request.urlopen(req, timeout=8) as resp:
        payload = json.loads(resp.read().decode("utf-8", errors="ignore"))
    translated = str((payload.get("responseData") or {}).get("translatedText") or "").strip()
    return translated


def cmd_translate(text, target, ui_lang):
    clean = str(text or "").strip()
    if not clean:
        out_json({"ok": False, "code": "empty_text", "error": "No text to translate."})
        return 1
    if len(clean) > 4500:
        clean = clean[:4500]

    req_target = str(target or "auto").strip()
    is_auto = (req_target == "" or req_target.lower() == "auto")
    tl = _pick_auto_target_lang(clean, ui_lang) if is_auto else req_target

    try:
        translated, src = _google_translate(clean, tl)
        # If auto mode picked the same language as detected source, flip automatically
        if is_auto and src and src.split("-")[0] == tl.split("-")[0]:
            alt_tl = "en" if tl.lower().startswith(("ru", "uk")) else "ru"
            translated2, src2 = _google_translate(clean, alt_tl)
            if translated2:
                translated, src, tl = translated2, (src2 or src), alt_tl
        if translated:
            out_json({
                "ok": True,
                "translated": translated,
                "sourceLang": src or "auto",
                "targetLang": tl,
            })
            return 0
    except Exception:
        pass

    try:
        fb_src = "ru" if tl.lower().startswith("en") else "en"
        fb = _mymemory_translate(clean, fb_src, tl)
        if fb:
            out_json({
                "ok": True,
                "translated": fb,
                "sourceLang": fb_src,
                "targetLang": tl,
            })
            return 0
    except Exception:
        pass

    out_json({"ok": False, "code": "translate_failed", "error": "Could not translate text. Check your network connection."})
    return 1


# --- Multi-WM global hotkey management (explicitly user-triggered from Settings.qml) ---

HOTKEY_MARKER = "serpantinum-quick-lens-hotkey"
HOTKEY_CMD_ARGV = [
    "serpantinum", "ipc", "call", "plugins", "call",
    "eclipsefatima.quick-lens", "circleSearch", "visual",
]
HOTKEY_CMD_STR = " ".join(HOTKEY_CMD_ARGV)

_VALID_KEY_RE = re.compile(r"^[A-Za-z0-9_]+$")
_VALID_MODS = ("Super", "Ctrl", "Alt", "Shift")


def _parse_hotkey(combo):
    raw = str(combo or "").strip()
    if not raw:
        return [], ""
    parts = [p.strip() for p in raw.split("+") if p.strip()]
    mods = []
    key = ""
    mod_aliases = {
        "super": "Super", "meta": "Super", "mod": "Super", "mod4": "Super", "win": "Super",
        "ctrl": "Ctrl", "control": "Ctrl",
        "alt": "Alt", "mod1": "Alt",
        "shift": "Shift",
    }
    for p in parts:
        low = p.lower()
        if low in mod_aliases:
            m = mod_aliases[low]
            if m not in mods:
                mods.append(m)
        else:
            key = p
    mods = [m for m in _VALID_MODS if m in mods]
    if not key or not _VALID_KEY_RE.match(key):
        return [], ""
    return mods, key


def _atomic_write_text(path, content):
    real_path = os.path.realpath(path)
    parent_dir = os.path.dirname(real_path)
    os.makedirs(parent_dir, exist_ok=True)
    mode = None
    if os.path.exists(real_path):
        try:
            mode = os.stat(real_path).st_mode & 0o777
        except OSError:
            mode = None
        # Keep a backup next to the resolved target before overwriting
        shutil.copy2(real_path, real_path + ".bak")
    fd, tmp_path = tempfile.mkstemp(prefix=".ql-hk-", dir=parent_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        if mode is not None:
            try:
                os.chmod(tmp_path, mode)
            except OSError:
                pass
        os.replace(tmp_path, real_path)
    finally:
        if os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except OSError:
                pass


def _kdl_find_binds_block(lines):
    """Return (open_line_idx, close_line_idx) of top-level `binds { ... }` in a KDL file, or (-1, -1)."""
    in_block_comment = False
    depth = 0
    binds_open = -1
    binds_depth = -1

    for idx, line in enumerate(lines):
        i = 0
        n = len(line)
        in_str = False
        esc = False
        code_chars = []
        while i < n:
            ch = line[i]
            nxt = line[i + 1] if i + 1 < n else ""
            if in_block_comment:
                if ch == "*" and nxt == "/":
                    in_block_comment = False
                    i += 2
                    continue
                i += 1
                continue
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
                i += 1
                continue
            if ch == "/" and nxt == "/":
                break
            if ch == "/" and nxt == "*":
                in_block_comment = True
                i += 2
                continue
            if ch == '"':
                in_str = True
                code_chars.append(ch)
                i += 1
                continue
            code_chars.append(ch)
            i += 1

        stripped = "".join(code_chars)
        if binds_open < 0 and depth == 0 and re.match(r"^\s*binds\b.*\{", stripped):
            binds_open = idx
            binds_depth = depth

        for ch in stripped:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth = max(0, depth - 1)
                if binds_open >= 0 and depth == binds_depth:
                    return binds_open, idx
    return -1, -1


def _norm_combo_key(combo_str):
    parts = [p.strip().lower() for p in str(combo_str or "").split("+") if p.strip()]
    mapped = []
    for p in parts:
        if p in ("mod", "mod4", "super", "meta", "win"):
            mapped.append("super")
        elif p in ("ctrl", "control"):
            mapped.append("ctrl")
        elif p in ("alt", "mod1"):
            mapped.append("alt")
        else:
            mapped.append(p)
    if len(mapped) <= 1:
        return "+".join(mapped)
    return "+".join(sorted(mapped[:-1]) + [mapped[-1]])


def _kdl_has_duplicate_key(lines, start_idx, end_idx, combo_str):
    want = _norm_combo_key(combo_str)
    for ln in lines[start_idx:end_idx + 1]:
        s = re.sub(r"//.*$", "", ln).strip()
        if not s or s.startswith("binds"):
            continue
        m = re.match(r'^"?([A-Za-z0-9_+-]+)"?\s*(?:\{|[a-zA-Z])', s)
        if m and _norm_combo_key(m.group(1)) == want:
            return True
    return False


def _toml_find_keybinds_section(lines):
    """Return (header_idx, next_section_idx) for [keybinds] in a TOML file, or (-1, -1)."""
    hdr = -1
    for idx, line in enumerate(lines):
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if re.match(r"^\[\s*keybinds\s*\]\s*(?:#.*)?$", s):
            hdr = idx
            continue
        if hdr >= 0 and re.match(r"^\[[^\[\]]+\]\s*(?:#.*)?$", s):
            return hdr, idx
    if hdr >= 0:
        return hdr, len(lines)
    return -1, -1


def _toml_has_duplicate_key(lines, start_idx, end_idx, combo_str):
    want = _norm_combo_key(combo_str)
    for ln in lines[start_idx + 1:end_idx]:
        s = ln.strip()
        if not s or s.startswith("#"):
            continue
        m = re.match(r'^(?:"([^"]+)"|\'([^\']+)\'|([A-Za-z0-9_+-]+))\s*=', s)
        if m:
            found = (m.group(1) or m.group(2) or m.group(3) or "").strip()
            if _norm_combo_key(found) == want:
                return True
    return False


def _strip_marked_block(lines):
    out = []
    i = 0
    while i < len(lines):
        if HOTKEY_MARKER in lines[i]:
            i += 2  # skip marker comment line and the single managed bind line below it
            continue
        out.append(lines[i])
        i += 1
    while out and out[-1].strip() == "":
        out.pop()
    return out


def _mango_key(key):
    m = {"Space": "space", "Page_Up": "Prior", "Page_Down": "Next"}
    return m.get(key, key.upper() if len(key) == 1 else key)


def _niri_key(key):
    m = {"Page_Up": "Page_Up", "Page_Down": "Page_Down", "Return": "Return", "Space": "Space"}
    return m.get(key, key.upper() if len(key) == 1 else key)


def _sway_key(key):
    m = {"Space": "space", "Page_Up": "Prior", "Page_Down": "Next"}
    return m.get(key, key.lower() if len(key) == 1 else key)


def _find_wm_keybinds_file(wm):
    home = os.path.expanduser("~")
    if wm == "mango":
        for p in (
            os.path.join(home, ".config/mango/config/keybinds.conf"),
            os.path.join(home, ".config/mango/config.conf"),
        ):
            if os.path.exists(p):
                return p, "mango"
        return os.path.join(home, ".config/mango/config/keybinds.conf"), "mango"
    if wm == "hyprland":
        lua_p = os.path.join(home, ".config/hypr/config/keybinds.lua")
        if os.path.exists(lua_p):
            return lua_p, "hypr_lua"
        conf_p = os.path.join(home, ".config/hypr/hyprland.conf")
        if os.path.exists(conf_p):
            return conf_p, "hypr_conf"
        return lua_p, "hypr_lua"
    if wm == "niri":
        for p in (
            os.path.join(home, ".config/niri/config/keybinds.kdl"),
            os.path.join(home, ".config/niri/config.kdl"),
        ):
            if os.path.exists(p):
                return p, "niri"
        return os.path.join(home, ".config/niri/config/keybinds.kdl"), "niri"
    if wm == "sway":
        for p in (
            os.path.join(home, ".config/sway/configDir/keybinds"),
            os.path.join(home, ".config/sway/config"),
        ):
            if os.path.exists(p):
                return p, "sway"
        return os.path.join(home, ".config/sway/configDir/keybinds"), "sway"
    if wm == "umbriel":
        for p in (
            os.path.join(home, ".config/umbriel/config/keybinds.toml"),
            os.path.join(home, ".config/umbriel/config.toml"),
        ):
            if os.path.exists(p):
                return p, "umbriel"
        return os.path.join(home, ".config/umbriel/config/keybinds.toml"), "umbriel"
    return "", "unknown"


def _reload_wm_config(wm):
    if wm == "mango":
        ok, _ = _run_ok(["mmsg", "dispatch", "reload_config"], timeout=3.0)
        return ok
    if wm == "hyprland":
        ok, _ = _run_ok(["hyprctl", "reload"], timeout=3.0)
        return ok
    if wm == "sway":
        ok, _ = _run_ok(["swaymsg", "reload"], timeout=3.0)
        return ok
    if wm == "niri":
        return True  # Niri hot-reloads config files automatically
    if wm == "umbriel":
        ok, _ = _run_ok(["umbriel", "msg", "reload"], timeout=3.0)
        return ok
    return False


def cmd_hotkey_info():
    wm = detect_compositor()
    cfg_path, fmt = _find_wm_keybinds_file(wm)
    out_json({
        "ok": True,
        "wm": wm,
        "format": fmt,
        "configPath": cfg_path,
        "supported": wm != "unknown",
        "command": HOTKEY_CMD_STR,
    })
    return 0


def cmd_set_hotkey(combo):
    wm = detect_compositor()
    cfg_path, fmt = _find_wm_keybinds_file(wm)
    if wm == "unknown" or not cfg_path:
        out_json({
            "ok": False,
            "code": "unsupported_wm",
            "wm": wm,
            "command": HOTKEY_CMD_STR,
            "error": "Unsupported Wayland compositor. Bind the command manually in your WM config.",
        })
        return 1

    combo_clean = str(combo or "").strip()
    mods, key = _parse_hotkey(combo_clean)
    if combo_clean and not key:
        out_json({"ok": False, "code": "invalid_combo", "wm": wm, "error": "Invalid key combination."})
        return 1

    existing_text = ""
    if os.path.exists(cfg_path):
        try:
            with open(cfg_path, "r", encoding="utf-8", errors="replace") as f:
                existing_text = f.read()
        except OSError as e:
            out_json({"ok": False, "code": "read_failed", "wm": wm, "error": str(e)})
            return 1

    lines = existing_text.splitlines()
    cleaned = _strip_marked_block(lines)

    if key:
        if fmt == "mango":
            mod_map = {"Super": "SUPER", "Ctrl": "CTRL", "Alt": "ALT", "Shift": "SHIFT"}
            mod_str = "+".join(mod_map[m] for m in mods) if mods else "NONE"
            cleaned.append("")
            cleaned.append(f"# {HOTKEY_MARKER}")
            cleaned.append(f"bind={mod_str},{_mango_key(key)},spawn,{HOTKEY_CMD_STR}")
        elif fmt == "hypr_lua":
            mod_map = {"Super": "SUPER", "Ctrl": "CTRL", "Alt": "ALT", "Shift": "SHIFT"}
            parts = [mod_map[m] for m in mods] + [_mango_key(key)]
            combo_lua = " + ".join(parts)
            cleaned.append("")
            cleaned.append(f"-- {HOTKEY_MARKER}")
            cleaned.append(f'hl.bind("{combo_lua}", hl.dsp.exec_cmd("{HOTKEY_CMD_STR}"))')
        elif fmt == "hypr_conf":
            mod_map = {"Super": "SUPER", "Ctrl": "CTRL", "Alt": "ALT", "Shift": "SHIFT"}
            mod_str = " ".join(mod_map[m] for m in mods)
            cleaned.append("")
            cleaned.append(f"# {HOTKEY_MARKER}")
            cleaned.append(f"bind = {mod_str}, {_mango_key(key)}, exec, {HOTKEY_CMD_STR}")
        elif fmt == "sway":
            mod_map = {"Super": "Mod4", "Ctrl": "Control", "Alt": "Mod1", "Shift": "Shift"}
            parts = [mod_map[m] for m in mods] + [_sway_key(key)]
            cleaned.append("")
            cleaned.append(f"# {HOTKEY_MARKER}")
            cleaned.append(f"bindsym {'+'.join(parts)} exec {HOTKEY_CMD_STR}")
        elif fmt == "niri":
            mod_map = {"Super": "Super", "Ctrl": "Ctrl", "Alt": "Alt", "Shift": "Shift"}
            parts = [mod_map[m] for m in mods] + [_niri_key(key)]
            combo_kdl = "+".join(parts)
            spawn_args = " ".join(f'"{a}"' for a in HOTKEY_CMD_ARGV)
            block = [
                f"    // {HOTKEY_MARKER}",
                f"    {combo_kdl} {{ spawn {spawn_args}; }}",
            ]
            b_open, b_close = _kdl_find_binds_block(cleaned)
            if b_open >= 0 and b_close >= b_open:
                if _kdl_has_duplicate_key(cleaned, b_open, b_close, combo_kdl):
                    out_json({
                        "ok": False,
                        "code": "duplicate_key",
                        "wm": wm,
                        "error": f"Shortcut {combo_kdl} is already bound in Niri config.",
                    })
                    return 1
                close_line = cleaned[b_close]
                if close_line.strip() == "}":
                    cleaned = cleaned[:b_close] + block + cleaned[b_close:]
                else:
                    # Single-line block like `binds { ... }`: split before its closing brace
                    brace_pos = close_line.rfind("}")
                    before = close_line[:brace_pos].rstrip()
                    after = close_line[brace_pos:]
                    cleaned = cleaned[:b_close] + ([before] if before else []) + block + [after] + cleaned[b_close + 1:]
            else:
                if cleaned:
                    cleaned.append("")
                cleaned.extend(["binds {"] + block + ["}"])
        elif fmt == "umbriel":
            mod_map = {"Super": "Mod", "Ctrl": "Ctrl", "Alt": "Alt", "Shift": "Shift"}
            parts = [mod_map[m] for m in mods] + [_niri_key(key)]
            combo_toml = "+".join(parts)
            block = [
                f"# {HOTKEY_MARKER}",
                f'"{combo_toml}" = {{ action = "spawn {HOTKEY_CMD_STR}", repeat = false }}',
            ]
            sec_start, sec_end = _toml_find_keybinds_section(cleaned)
            if sec_start >= 0:
                if _toml_has_duplicate_key(cleaned, sec_start, sec_end, combo_toml):
                    out_json({
                        "ok": False,
                        "code": "duplicate_key",
                        "wm": wm,
                        "error": f"Shortcut {combo_toml} is already bound in Umbriel config.",
                    })
                    return 1
                insert_at = sec_end
                while insert_at > sec_start + 1 and cleaned[insert_at - 1].strip() == "":
                    insert_at -= 1
                suffix = [""] if (sec_end < len(cleaned) and (insert_at == sec_end or cleaned[insert_at].strip() != "")) else []
                cleaned = cleaned[:insert_at] + block + suffix + cleaned[insert_at:]
            else:
                if cleaned:
                    cleaned.append("")
                cleaned.extend(["[keybinds]"] + block)

    new_text = "\n".join(cleaned) + ("\n" if cleaned else "")
    try:
        _atomic_write_text(cfg_path, new_text)
    except OSError as e:
        out_json({"ok": False, "code": "write_failed", "wm": wm, "error": str(e)})
        return 1

    reloaded = _reload_wm_config(wm)
    canonical = "+".join(mods + [key]) if key else ""
    out_json({
        "ok": True,
        "wm": wm,
        "configPath": cfg_path,
        "combo": canonical,
        "reloaded": reloaded,
    })
    return 0


def capture_with_slurp(dst_png, upscale_for_ocr=False):
    grim = shutil.which("grim")
    slurp = shutil.which("slurp")
    if not grim or not slurp:
        return False, "no_capture_tools", "grim and slurp are required."
    sl = subprocess.run(
        [slurp, "-d", "-b", "#18182566", "-c", "#cba6f7ff", "-w", "2"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=120,
    )
    if sl.returncode != 0 or not (sl.stdout or "").strip():
        return False, "cancelled", ""
    gr = subprocess.run([grim, "-g", sl.stdout.strip(), "-l", "0", dst_png], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=10)
    if gr.returncode != 0 or not os.path.exists(dst_png):
        return False, "grim_failed", (gr.stderr or "grim failed.").strip()
    if upscale_for_ocr:
        magick = shutil.which("magick")
        if magick:
            try:
                w, h = read_png_size(dst_png)
                if w < 600 or h < 200:
                    subprocess.run([magick, dst_png, "-resize", "200%", "-sharpen", "0x1", dst_png],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8)
            except Exception:
                pass
    return True, "", ""


def cmd_process_slurp(args):
    if args.mode == "qr" and not shutil.which("zbarimg"):
        out_json({"ok": False, "code": "no_zbar", "error": "zbarimg (zbar) is not installed."})
        return 1
    if args.mode in ("ocr", "search_text") and not shutil.which("tesseract"):
        out_json({"ok": False, "code": "no_tesseract", "error": "tesseract is not installed."})
        return 1

    upscale = args.mode in ("ocr", "search_text")
    with tempfile.TemporaryDirectory(prefix="serp-lens-") as tmp_dir:
        crop_png = os.path.join(tmp_dir, "crop.png")
        ok, code, err = capture_with_slurp(crop_png, upscale_for_ocr=upscale)
        if not ok:
            out_json({"ok": False, "code": code, "error": err})
            return 0 if code == "cancelled" else 1
        if args.mode == "qr":
            val = run_qr(crop_png)
            if not val:
                out_json({"ok": False, "code": "no_qr", "error": "No QR code found."})
                return 1
            out_json({"ok": True, "kind": "qr", "text": val})
            return 0
        if args.mode in ("ocr", "search_text"):
            txt = run_ocr(crop_png, args.lang, args.cache_dir)
            if not txt:
                qval = run_qr(crop_png)
                if qval:
                    out_json({"ok": True, "kind": "qr", "text": qval})
                    return 0
                out_json({"ok": False, "code": "empty_ocr", "error": "No text found."})
                return 1
            out_json({"ok": True, "kind": args.mode, "text": txt})
            return 0

        # Visual slurp: decode QR locally first before any upload (never upload without zbarimg!)
        has_zbar = shutil.which("zbarimg") is not None
        qval = run_qr(crop_png) if has_zbar else ""
        if qval:
            out_json({"ok": True, "kind": "qr", "text": qval})
            return 0
        hl = "ru" if str(args.hl).lower().startswith("ru") else "en"
        wm = detect_compositor()
        use_existing_tab = bool(args.prefer_tab) and wm_has_browser_window(wm)
        img_url = upload_tmpfiles_60m(crop_png) if (args.allow_upload and has_zbar) else ""
        if img_url:
            target_url = _visual_search_url(args.engine, hl, img_url)
            opened = False
            if args.profile_dir:
                opened, _ = open_floating_app_window(target_url, args.profile_dir, prefer_tab=use_existing_tab)
            out_json({"ok": True, "kind": "visual", "url": target_url, "method": "upload", "opened": opened})
            return 0
        if use_existing_tab and args.engine == "lens":
            ok_tab, _ = open_google_lens_via_browser_tab(crop_png, hl=hl)
            if ok_tab:
                out_json({
                    "ok": True,
                    "kind": "visual",
                    "url": _visual_search_url(args.engine, hl, ""),
                    "method": "direct_tab",
                    "opened": True,
                })
                return 0
        copied = copy_image_to_clipboard(crop_png) if args.allow_clipboard else False
        target_url = _visual_search_url(args.engine, hl, "")
        opened = False
        browser_kind = ""
        if args.profile_dir:
            opened, browser_kind = open_floating_app_window(
                target_url,
                args.profile_dir,
                image_path=crop_png,
                prefer_tab=use_existing_tab,
            )
        method = "local_auto" if browser_kind == "chromium" else ("clipboard" if copied else "browser")
        out_json({"ok": True, "kind": "visual", "url": target_url, "method": method, "opened": opened})
        return 0


def main():
    # Ensure TemporaryDirectory cleanup runs even when cancelled via SIGTERM/SIGINT
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    signal.signal(signal.SIGINT, lambda *_: sys.exit(130))

    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_la = sub.add_parser("langs")
    p_la.add_argument("--cache-dir", default="")

    p_fr = sub.add_parser("freeze")
    p_fr.add_argument("out_dir")
    p_fr.add_argument("outputs", nargs="*")

    p_wd = sub.add_parser("words")
    p_wd.add_argument("source")
    p_wd.add_argument("--lang", default="eng")
    p_wd.add_argument("--cache-dir", default="")

    p_lp = sub.add_parser("lens-popup")
    p_lp.add_argument("--source", required=True)
    p_lp.add_argument("--rx", type=float, required=True)
    p_lp.add_argument("--ry", type=float, required=True)
    p_lp.add_argument("--rw", type=float, required=True)
    p_lp.add_argument("--rh", type=float, required=True)
    p_lp.add_argument("--sel-cx", type=float, default=-1.0)
    p_lp.add_argument("--screen", default="")
    p_lp.add_argument("--engine", default="lens")
    p_lp.add_argument("--hl", default="en")
    p_lp.add_argument("--profile-dir", default="")
    p_lp.add_argument("--allow-upload", action="store_true")
    p_lp.add_argument("--allow-clipboard", action="store_true")
    p_lp.add_argument("--prefer-tab", action="store_true")

    p_lh = sub.add_parser("lens-helper")
    p_lh.add_argument("--wm", default="")
    p_lh.add_argument("--ext-dir", required=True)
    p_lh.add_argument("--pid-file", default="")
    p_lh.add_argument("--sel-cx", type=float, default=-1.0)
    p_lh.add_argument("--screen", default="")
    p_lh.add_argument("--existing-ids", default="")
    p_lh.add_argument("--image-path", default="")

    p_lts = sub.add_parser("lens-tab-submit")
    p_lts.add_argument("--image-path", required=True)
    p_lts.add_argument("--hl", default="en")

    p_cl = sub.add_parser("cleanup")
    p_cl.add_argument("--cache-dir", required=True)
    p_cl.add_argument("paths", nargs="*")

    sub.add_parser("hotkey-info")

    p_hk = sub.add_parser("set-hotkey")
    p_hk.add_argument("--combo", default="")

    p_tr = sub.add_parser("translate")
    p_tr.add_argument("--text", required=True)
    p_tr.add_argument("--target", default="auto")
    p_tr.add_argument("--ui-lang", default="en")

    p_oc = sub.add_parser("ocr-crop")
    p_oc.add_argument("--mode", choices=["ocr", "qr", "search_text"], default="ocr")
    p_oc.add_argument("--lang", default="eng")
    p_oc.add_argument("--cache-dir", default="")
    p_oc.add_argument("--source", required=True)
    p_oc.add_argument("--rx", type=float, required=True)
    p_oc.add_argument("--ry", type=float, required=True)
    p_oc.add_argument("--rw", type=float, required=True)
    p_oc.add_argument("--rh", type=float, required=True)

    p_oa = sub.add_parser("open-app")
    p_oa.add_argument("url")
    p_oa.add_argument("--profile-dir", default="")
    p_oa.add_argument("--sel-cx", type=float, default=-1.0)
    p_oa.add_argument("--screen", default="")
    p_oa.add_argument("--prefer-tab", action="store_true")

    p_pr = sub.add_parser("process")
    p_pr.add_argument("--mode", choices=["ocr", "qr", "search_text", "visual"], required=True)
    p_pr.add_argument("--lang", default="eng")
    p_pr.add_argument("--cache-dir", default="")
    p_pr.add_argument("--engine", default="lens")
    p_pr.add_argument("--hl", default="en")
    p_pr.add_argument("--slurp", action="store_true")
    p_pr.add_argument("--profile-dir", default="")
    p_pr.add_argument("--allow-upload", action="store_true")
    p_pr.add_argument("--allow-clipboard", action="store_true")
    p_pr.add_argument("--prefer-tab", action="store_true")

    args = parser.parse_args()
    if args.cmd == "langs":
        return cmd_langs(args.cache_dir)
    if args.cmd == "freeze":
        return cmd_freeze(args.out_dir, args.outputs)
    if args.cmd == "words":
        return cmd_words(args.source, args.lang, args.cache_dir)
    if args.cmd == "lens-popup":
        return cmd_lens_popup(args)
    if args.cmd == "lens-helper":
        return cmd_lens_helper(args)
    if args.cmd == "lens-tab-submit":
        return cmd_lens_tab_submit(args)
    if args.cmd == "cleanup":
        return cmd_cleanup(args.cache_dir, args.paths)
    if args.cmd == "hotkey-info":
        return cmd_hotkey_info()
    if args.cmd == "set-hotkey":
        return cmd_set_hotkey(args.combo)
    if args.cmd == "translate":
        return cmd_translate(args.text, args.target, args.ui_lang)
    if args.cmd == "ocr-crop":
        return cmd_ocr_crop(args)
    if args.cmd == "open-app":
        return cmd_open_app(args.url, args.profile_dir, sel_cx=args.sel_cx, screen_name=args.screen, prefer_tab=bool(args.prefer_tab))
    if args.cmd == "process":
        return cmd_process_slurp(args)
    return 1


if __name__ == "__main__":
    sys.exit(main())
