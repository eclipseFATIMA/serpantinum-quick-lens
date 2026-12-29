#!/usr/bin/env python3
"""Fast parallel backend for Serpantinum Quick Lens.

Runs QR scan, OCR, SauceNAO (anime/art/characters), trace.moe (anime scenes),
and Bing direct visual search (general objects/products/logos) IN PARALLEL
(~1.5s total) so all results render right inside the integrated QML overlay!
"""

import argparse
import base64
import concurrent.futures
import html as htmlmod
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
import xml.etree.ElementTree as ET

CHROME_UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)


def out_json(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def read_png_size(path):
    with open(path, "rb") as f:
        header = f.read(24)
    if len(header) < 24 or header[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Not a valid PNG file")
    return struct.unpack(">II", header[16:24])


def domain_of(url):
    try:
        host = urllib.parse.urlparse(url).netloc.lower()
        return host[4:] if host.startswith("www.") else host
    except Exception:
        return ""


def get_tessdata_dir():
    """Return user tessdata dir if custom *.traineddata exist there, linking system files."""
    user_dir = os.path.expanduser("~/.local/share/tessdata")
    if not os.path.isdir(user_dir):
        return ""
    try:
        has_data = any(f.endswith(".traineddata") for f in os.listdir(user_dir))
    except OSError:
        return ""
    if not has_data:
        return ""
    sys_dir = "/usr/share/tessdata"
    if os.path.isdir(sys_dir):
        try:
            for name in os.listdir(sys_dir):
                dst = os.path.join(user_dir, name)
                if not os.path.exists(dst):
                    if name.endswith(".traineddata") or name in ("configs", "tessconfigs"):
                        try:
                            os.symlink(os.path.join(sys_dir, name), dst)
                        except OSError:
                            pass
        except OSError:
            pass
    return user_dir


def tess_extra_args():
    d = get_tessdata_dir()
    return ["--tessdata-dir", d] if d else []


def list_tesseract_langs():
    tess = shutil.which("tesseract")
    if not tess:
        return []
    try:
        res = subprocess.run(
            [tess, "--list-langs"] + tess_extra_args(),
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


def resolve_tess_lang(lang):
    installed = list_tesseract_langs()
    req_parts = [p.strip() for p in str(lang or "eng").split("+") if p.strip()]
    if installed:
        valid = [p for p in req_parts if p in installed]
        return "+".join(valid) if valid else installed[0]
    return "+".join(req_parts) if req_parts else "eng"


def cmd_langs():
    langs = list_tesseract_langs()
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

    # 1. Group words into horizontal bands by vertical overlap.
    # Allow lowercase-only Russian words (x-height ~10px) to join tall words/code/parens (~24px) on the same line!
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

    # 2. Split each horizontal band into separate visual lines across column/pane gaps.
    # Use the band's median font height so inline icons (~24-32px) stay inside the line,
    # while true pane/sidebar gutters (~48px+) split cleanly into separate columns!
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

    # 3. Merge adjacent lines into visual paragraphs / columns (STRICT positive horizontal overlap!)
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
            # Require genuine positive horizontal overlap so adjacent sidebars/panes NEVER merge!
            p_w = max(1.0, float(p["right"] - p["left"]))
            h_ov = min(ln["right"], p["right"]) - max(ln["left"], p["left"])
            if h_ov <= 0 or (h_ov / min(ln_w, p_w)) < 0.25:
                continue
            # Reject if line starts way to the left/right outside a different pane boundary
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

    # 4. Emit words in clean reading order with paragraph & line indices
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


def cmd_words(src_png, lang):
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

    use_lang = resolve_tess_lang(lang)
    try:
        res = subprocess.run(
            [tess, src_png, "stdout"] + tess_extra_args() + ["-l", use_lang, "--psm", "3", "tsv"],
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
        # Keep real words & inline operators/punctuation (( ) * = ≥ → — %), drop low-conf icon specks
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


def run_ocr(img_path, lang):
    tess = shutil.which("tesseract")
    if not tess:
        return ""
    use_lang = resolve_tess_lang(lang)
    try:
        res = subprocess.run(
            [tess, img_path, "stdout"] + tess_extra_args() + ["-l", use_lang, "--psm", "6"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
        )
        if res.returncode != 0:
            return ""
        lines = [ln.rstrip() for ln in (res.stdout or "").splitlines()]
        text = "\n".join(lines).strip()
        # Reject symbol-only OCR noise produced on pure illustrations/photos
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


def search_saucenao(img_bytes):
    """Direct binary POST to SauceNAO (~0.7s) — unbeatable for anime characters, art & wallpapers!"""
    b = "----SN" + uuid.uuid4().hex
    body = (
        f"--{b}\r\n"
        f'Content-Disposition: form-data; name="file"; filename="q.jpg"\r\n'
        f"Content-Type: image/jpeg\r\n\r\n"
    ).encode("utf-8") + img_bytes + f"\r\n--{b}--\r\n".encode("utf-8")

    req = urllib.request.Request(
        "https://saucenao.com/search.php",
        data=body,
        headers={
            "Content-Type": f"multipart/form-data; boundary={b}",
            "User-Agent": CHROME_UA,
            "Referer": "https://saucenao.com/",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=4.5) as resp:
            txt = resp.read().decode("utf-8", errors="ignore")
    except Exception:
        return "", []

    matches = []
    best_label = ""
    for blk in re.findall(r'<table class="resulttable">(.*?)</table>', txt, re.S):
        sim_m = re.search(r'class="resultsimilarityinfo">([^<]+)<', blk)
        try:
            sim = float(sim_m.group(1).replace("%", "").strip()) if sim_m else 0.0
        except ValueError:
            sim = 0.0
        if sim < 62.0:
            continue

        th_m = re.search(r'class="resultimage".*?(?:data-src|src)="(https?://[^"]+)"', blk, re.S)
        thumb = htmlmod.unescape(th_m.group(1)) if th_m else ""
        if "static/banner" in thumb or "blocked" in thumb:
            thumb = ""

        # Extract character/material/title from entire block
        title_m = re.search(r'class="resulttitle">(.*?)</div>', blk, re.S)
        title = htmlmod.unescape(re.sub(r"<[^>]+>", " ", title_m.group(1))).strip() if title_m else ""
        title = re.sub(r"\s+", " ", title)

        # Extract Character(s) and Material (series) specifically!
        char_m = re.search(r'Characters?:\s*</strong>\s*([^<]+)', blk, re.I)
        mat_m = re.search(r'Material:\s*</strong>\s*([^<]+)', blk, re.I)
        creator_m = re.search(r'(?:Creator|Author|Artist)\(?s?\)?:\s*</strong>\s*([^<]+)', blk, re.I)

        char_s = htmlmod.unescape(char_m.group(1)).strip() if char_m else ""
        mat_s = htmlmod.unescape(mat_m.group(1)).strip() if mat_m else ""
        creator_s = htmlmod.unescape(creator_m.group(1)).strip() if creator_m else ""

        display_title = ""
        if char_s and mat_s:
            display_title = f"{char_s} ({mat_s})"
        elif char_s:
            display_title = char_s
        elif title:
            display_title = title
        elif mat_s:
            display_title = mat_s
        else:
            continue

        # Find real external link (Pixiv, Danbooru, Gelbooru, AniList, MangaDex, etc.)
        ext_urls = [
            htmlmod.unescape(u)
            for u in re.findall(r'href="(https?://[^"]+)"', blk)
            if "saucenao.com" not in u and "google.com/search" not in u
        ]
        dest_url = ext_urls[0] if ext_urls else ("https://www.google.com/search?q=" + urllib.parse.quote(display_title))
        sub = f"{int(round(sim))}%"
        if creator_s:
            sub += f" · {creator_s}"
        elif ext_urls:
            sub += f" · {domain_of(dest_url)}"

        if not best_label and sim >= 62.0:
            best_label = display_title

        matches.append({
            "title": display_title[:90],
            "url": dest_url,
            "thumb": thumb,
            "domain": sub[:45],
            "score": sim,
        })
        if len(matches) >= 6:
            break

    return best_label, matches


def search_tracemoe(img_bytes):
    """Direct binary POST to trace.moe (~0.5s) for exact anime frames."""
    req = urllib.request.Request(
        "https://api.trace.moe/search?anilistInfo",
        data=img_bytes,
        headers={"Content-Type": "image/jpeg", "User-Agent": "SerpantinumQuickLens/1.0"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=3.5) as resp:
            data = json.loads(resp.read().decode("utf-8", errors="ignore"))
    except Exception:
        return "", []

    matches = []
    best = ""
    for item in (data.get("result") or [])[:3]:
        sim = float(item.get("similarity") or 0.0) * 100.0
        if sim < 91.0:
            continue
        al = item.get("anilist") or {}
        titles = al.get("title") or {}
        name = str(titles.get("english") or titles.get("romaji") or titles.get("native") or "").strip()
        if not name:
            continue
        ep = item.get("episode")
        al_id = al.get("id")
        dest = f"https://anilist.co/anime/{al_id}" if al_id else ("https://www.google.com/search?q=" + urllib.parse.quote(name))
        sub = f"{int(round(sim))}%" + (f" · Ep {ep}" if ep else " · AniList")
        if not best:
            best = name
        matches.append({
            "title": name[:90],
            "url": dest,
            "thumb": str(item.get("image") or ""),
            "domain": sub,
            "score": sim,
        })
    return best, matches


def search_bing_visual_direct(img_bytes):
    """Direct binary POST to Bing Visual Search (~1.3s, NO third-party upload!)."""
    b = "----BVS" + uuid.uuid4().hex
    b64 = base64.b64encode(img_bytes).decode("ascii")
    body = (
        f"--{b}\r\nContent-Disposition: form-data; name=\"imgurl\"\r\n\r\n\r\n"
        f"--{b}\r\nContent-Disposition: form-data; name=\"cbir\"\r\n\r\nsbi\r\n"
        f"--{b}\r\nContent-Disposition: form-data; name=\"imageBin\"\r\n\r\n{b64}\r\n"
        f"--{b}--\r\n"
    ).encode("utf-8")

    req = urllib.request.Request(
        "https://www.bing.com/images/search?view=detailv2&iss=sbiupload&FORM=SBIVSP&sbisrc=ImgDropper",
        data=body,
        headers={
            "Content-Type": f"multipart/form-data; boundary={b}",
            "User-Agent": CHROME_UA,
            "Referer": "https://www.bing.com/visualsearch",
            "Origin": "https://www.bing.com",
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.8",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=4.5) as resp:
            final_url = resp.url
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(final_url).query)
        guess = qs.get("q", [""])[0].strip()
        if guess and not guess.lower().startswith("imgurl:"):
            return guess
    except Exception:
        pass
    return ""


def fetch_bing_image_cards(query, limit=6):
    q = str(query or "").strip()
    if not q:
        return []
    url = "https://www.bing.com/images/async?adlt=strict&q=" + urllib.parse.quote(q) + f"&first=1&count={limit + 4}"
    try:
        req = urllib.request.Request(url, headers={"User-Agent": CHROME_UA, "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.8"})
        with urllib.request.urlopen(req, timeout=3.5) as resp:
            body = resp.read().decode("utf-8", errors="ignore")
    except Exception:
        return []

    cards = []
    seen = set()
    for raw_m in re.findall(r'm="([^"]+)"', body):
        try:
            d = json.loads(htmlmod.unescape(raw_m))
        except Exception:
            continue
        purl = str(d.get("purl") or d.get("murl") or "").strip()
        turl = str(d.get("turl") or "").strip()
        title = htmlmod.unescape(str(d.get("t") or "")).strip()
        if not purl or not turl or purl in seen or not purl.startswith(("http://", "https://")):
            continue
        seen.add(purl)
        cards.append({
            "title": (title or domain_of(purl))[:85],
            "url": purl,
            "thumb": turl,
            "domain": domain_of(purl),
        })
        if len(cards) >= limit:
            break
    return cards


def _query_tokens(query):
    raw = re.findall(r"[\w]{3,}", str(query or "").lower())
    stop = {"the", "and", "for", "with", "from", "that", "this", "what", "how", "are", "you", "как", "что", "для", "или", "это"}
    toks = [t for t in raw if t not in stop]
    return toks if toks else raw


def _is_relevant(tokens, title, snippet, url):
    if not tokens:
        return True
    hay = f"{title} {snippet} {url}".lower()
    return any(t in hay for t in tokens)


def fetch_wikipedia_results(query, limit=3):
    q = str(query or "").strip()
    if not q:
        return []
    has_cyr = bool(re.search(r"[\u0400-\u04FF]", q))
    host = "ru.wikipedia.org" if has_cyr else "en.wikipedia.org"
    url = f"https://{host}/w/api.php?action=query&list=search&format=json&utf8=1&srlimit={limit}&srsearch=" + urllib.parse.quote(q)
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "SerpantinumQuickLens/1.0"})
        with urllib.request.urlopen(req, timeout=3.5) as resp:
            data = json.loads(resp.read().decode("utf-8", errors="ignore"))
    except Exception:
        return []

    out = []
    for item in (data.get("query", {}).get("search") or [])[:limit]:
        title = str(item.get("title") or "").strip()
        if not title:
            continue
        snippet = htmlmod.unescape(re.sub(r"<[^>]+>", "", str(item.get("snippet") or ""))).strip()
        out.append({
            "title": title + " — Wikipedia",
            "url": f"https://{host}/wiki/" + urllib.parse.quote(title.replace(" ", "_")),
            "domain": host,
            "snippet": snippet[:200],
        })
    return out


def fetch_web_results(query, limit=5):
    q = str(query or "").strip()
    if not q:
        return []
    tokens = _query_tokens(q)
    results = []
    seen = set()

    def _bing_rss():
        url = "https://www.bing.com/search?format=rss&adlt=strict&q=" + urllib.parse.quote(q)
        try:
            req = urllib.request.Request(url, headers={"User-Agent": CHROME_UA})
            with urllib.request.urlopen(req, timeout=3.5) as resp:
                root = ET.fromstring(resp.read())
            out = []
            for item in root.findall(".//item"):
                title = htmlmod.unescape((item.findtext("title") or "").strip())
                link = (item.findtext("link") or "").strip()
                desc = re.sub(r"\s+", " ", htmlmod.unescape((item.findtext("description") or "").strip()))
                if title and link.startswith(("http://", "https://")) and _is_relevant(tokens, title, desc, link):
                    out.append({"title": title, "url": link, "domain": domain_of(link), "snippet": desc[:200]})
            return out
        except Exception:
            return []

    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        f_bing = pool.submit(_bing_rss)
        f_wiki = pool.submit(fetch_wikipedia_results, q, 3)
        for item in f_bing.result() + f_wiki.result():
            if item["url"] not in seen:
                seen.add(item["url"])
                results.append(item)
                if len(results) >= limit:
                    break
    return results


def upload_catbox_for_handoff(img_path):
    """Upload crop ONLY when user clicks 'Google Lens' / 'Yandex' external handoff button."""
    with open(img_path, "rb") as f:
        img_bytes = f.read()
    b = "----QLCB" + uuid.uuid4().hex
    body = (
        f"--{b}\r\nContent-Disposition: form-data; name=\"reqtype\"\r\n\r\nfileupload\r\n"
        f"--{b}\r\nContent-Disposition: form-data; name=\"fileToUpload\"; filename=\"q.jpg\"\r\n"
        f"Content-Type: image/jpeg\r\n\r\n"
    ).encode("utf-8") + img_bytes + f"\r\n--{b}--\r\n".encode("utf-8")
    req = urllib.request.Request(
        "https://catbox.moe/user/api.php",
        data=body,
        headers={"Content-Type": f"multipart/form-data; boundary={b}", "User-Agent": "curl/8.10"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=12) as resp:
            u = resp.read().decode("utf-8", errors="ignore").strip()
            if u.startswith(("http://", "https://")):
                return u
    except Exception:
        pass
    return ""


def copy_image_to_clipboard(img_path):
    wl_copy = shutil.which("wl-copy")
    if not wl_copy or not os.path.exists(img_path):
        return False
    try:
        with open(img_path, "rb") as f:
            data = f.read()
        proc = subprocess.Popen(
            [wl_copy, "--type", "image/png"],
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


def cmd_analyze(args):
    """Ultra-fast (~1.5s) parallel visual + QR + OCR analysis for integrated overlay sheet!"""
    if not args.source or not os.path.exists(args.source):
        out_json({"ok": False, "code": "no_source", "error": "Frozen capture image not found."})
        return 1

    crop_out = args.crop_out
    ok, err = crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_out, max_dim=900, quality=84)
    if not ok:
        out_json({"ok": False, "code": "crop_failed", "error": err})
        return 1

    with open(crop_out, "rb") as f:
        img_bytes = f.read()

    with tempfile.TemporaryDirectory(prefix="serp-lens-") as tmp_dir:
        ocr_png = os.path.join(tmp_dir, "ocr.png")
        crop_image(args.source, args.rx, args.ry, args.rw, args.rh, ocr_png, upscale_for_ocr=True)
        ocr_src = ocr_png if os.path.exists(ocr_png) else crop_out

        # Run ALL engines in parallel! Total wall time = slowest single call (~1.4s)!
        qr_text = ""
        ocr_text = ""
        sn_best, sn_matches = "", []
        tm_best, tm_matches = "", []
        bing_guess = ""

        with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
            f_qr = pool.submit(run_qr, crop_out)
            f_ocr = pool.submit(run_ocr, ocr_src, args.lang)
            f_sn = pool.submit(search_saucenao, img_bytes) if args.allow_network else None
            f_tm = pool.submit(search_tracemoe, img_bytes) if args.allow_network else None
            f_bg = pool.submit(search_bing_visual_direct, img_bytes) if args.allow_network else None

            qr_text = f_qr.result()
            ocr_text = f_ocr.result()
            if f_sn:
                sn_best, sn_matches = f_sn.result()
            if f_tm:
                tm_best, tm_matches = f_tm.result()
            if f_bg:
                bing_guess = f_bg.result()

        # Combine ONLY genuine high-confidence visual matches (never fake text-search images!)
        best_guess = sn_best or tm_best
        visual_matches = []
        seen_urls = set()
        for m in (sn_matches + tm_matches):
            key = m["title"].lower() + "|" + m["url"]
            if key not in seen_urls:
                seen_urls.add(key)
                visual_matches.append(m)

        # Fetch web results ONLY if we have a real high-confidence match or recognized OCR text
        web_results = []
        search_q = best_guess or (ocr_text.splitlines()[0][:80] if ocr_text else "")
        if args.allow_network and search_q:
            web_results = fetch_web_results(search_q, 5)

        out_json({
            "ok": True,
            "cropPath": crop_out,
            "qrText": qr_text,
            "ocrText": ocr_text,
            "bestGuess": best_guess,
            "visualMatches": visual_matches[:6],
            "webResults": web_results[:5],
        })
        return 0


def cmd_search_text(query):
    q = str(query or "").strip()
    if not q:
        out_json({"ok": False, "error": "Empty query."})
        return 1
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        f_web = pool.submit(fetch_web_results, q, 6)
        f_imgs = pool.submit(fetch_bing_image_cards, q, 6)
        web = f_web.result()
        imgs = f_imgs.result()
    out_json({
        "ok": True,
        "kind": "search_text",
        "query": q,
        "webResults": web,
        "visualMatches": imgs,
    })
    return 0


def cmd_handoff(crop_path, engine):
    """Upload crop on-demand ONLY when user clicks Google Lens / Yandex / Bing button."""
    if not os.path.exists(crop_path):
        out_json({"ok": False, "error": "Crop not found."})
        return 1
    img_url = upload_catbox_for_handoff(crop_path)
    if img_url:
        enc = urllib.parse.quote(img_url, safe="")
        if engine == "yandex":
            url = f"https://yandex.com/images/search?rpt=imageview&url={enc}"
        elif engine == "bing":
            url = f"https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:{enc}"
        else:
            url = f"https://lens.google.com/uploadbyurl?url={enc}"
        out_json({"ok": True, "url": url, "method": "upload"})
        return 0
    copy_image_to_clipboard(crop_path)
    home = {
        "yandex": "https://yandex.com/images/",
        "bing": "https://www.bing.com/visualsearch",
    }.get(engine, "https://lens.google.com/")
    out_json({"ok": True, "url": home, "method": "clipboard"})
    return 0


LENS_APP_ID_PREFIXES = (
    "chrome-lens.google.com",
    "chrome-www.google.com__search",
    "chrome-www.bing.com__images",
    "chrome-yandex.",
)

LENS_WIN_W = 460
LENS_WIN_H = 700


def detect_compositor():
    """Detect active Wayland compositor matching Serpantinum's Compositor.qml order."""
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
    """Execute Hyprland dispatcher supporting both classic IPC and Serpantinum Lua hl.dsp.*."""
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
    """Return normalized list of open Quick Lens windows across all 5 Serpantinum WMs."""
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
    """Return logical (x, y, width, height) of target or focused monitor across all 5 WMs."""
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
    """Automatically float, size (460x700), and place the Lens window on the opposite side."""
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
    """Move floating Lens window smoothly by (dx, dy) on Hyprland, Sway, and Niri."""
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
    dst_ext = os.path.join(profile_dir, "lens_ext_rt")
    os.makedirs(dst_ext, exist_ok=True)
    for fname in ("manifest.json", "background.js", "content.js"):
        sp = os.path.join(src_ext, fname)
        if os.path.exists(sp):
            shutil.copy2(sp, os.path.join(dst_ext, fname))
    return dst_ext


def _start_lens_helper(ext_dir, profile_dir, wm, sel_cx, screen_name, existing_ids):
    """Spawn detached multi-WM helper that floats/positions Lens on the opposite side and serves drag."""
    if not ext_dir or wm == "unknown":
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
    """Lightweight ephemeral multi-WM helper: floats/places Lens on opposite side & handles drag bar."""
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

    class DragHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *a):
            pass

        def do_POST(self):
            if self.headers.get("X-Token") != token:
                self.send_response(403)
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
            json.dump({"port": port, "token": token, "dragMode": drag_mode, "wm": wm}, f)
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
        # Phase 1: Wait for the newly mapped Lens window across any of the 5 WMs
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
                # Re-verify once after 260ms in case Chromium snapped during initial map
                time.sleep(0.26)
                for w2 in wm_list_lens_windows(wm):
                    if w2["id"] == new_win["id"]:
                        if (not w2.get("floating")) or (wm != "niri" and (abs(w2["x"] - tx) > 20 or abs(w2["y"] - ty) > 20)):
                            wm_place_lens_window(wm, w2, tx, ty, tw, th)
                        break

        # Phase 2: Stay alive ONLY while at least one Lens window is open (hard cap 15 min)
        deadline = time.monotonic() + 900.0
        while time.monotonic() < deadline:
            time.sleep(2.0)
            if not wm_list_lens_windows(wm):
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


def open_floating_app_window(url, profile_dir="", sel_cx=-1.0, screen_name=""):
    """Launch URL in a compact movable Chromium --app window optimized for all Serpantinum WMs."""
    if not (url.startswith("http://") or url.startswith("https://")):
        return False
    if profile_dir:
        os.makedirs(profile_dir, exist_ok=True)
    wm = detect_compositor()
    ext_dir = _stage_runtime_extension(profile_dir)
    existing_ids = [w["id"] for w in wm_list_lens_windows(wm)] if wm != "unknown" else []
    _start_lens_helper(ext_dir, profile_dir, wm, sel_cx, screen_name, existing_ids)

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
            try:
                cmd = [
                    exe,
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
                return True
            except Exception:
                pass
    xdg = shutil.which("xdg-open")
    if xdg:
        try:
            subprocess.Popen([xdg, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            return True
        except Exception:
            pass
    return False


def cmd_lens_popup(args):
    """Fast crop + parallel QR check + catbox upload -> floating Google Lens mini-window!"""
    if not args.source or not os.path.exists(args.source):
        out_json({"ok": False, "code": "no_source", "error": "Frozen capture image not found."})
        return 1

    with tempfile.TemporaryDirectory(prefix="serp-lens-") as tmp_dir:
        crop_jpg = os.path.join(tmp_dir, "q.jpg")
        crop_png = os.path.join(tmp_dir, "q.png")
        # Compact 800px JPEG (~15-30KB) for fast upload while preserving sharp visual detail
        ok, err = crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_jpg, max_dim=800, quality=80)
        if not ok:
            out_json({"ok": False, "code": "crop_failed", "error": err})
            return 1

        if not args.allow_upload:
            crop_image(args.source, args.rx, args.ry, args.rw, args.rh, crop_png)

        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            f_qr = pool.submit(run_qr, crop_jpg) if shutil.which("zbarimg") else None
            f_up = pool.submit(upload_catbox_for_handoff, crop_jpg) if args.allow_upload else None

            qr_text = f_qr.result() if f_qr else ""
            if qr_text:
                out_json({
                    "ok": True,
                    "kind": "qr",
                    "qrText": qr_text,
                    "url": qr_text if qr_text.startswith(("http://", "https://")) else "",
                })
                return 0

            img_url = f_up.result() if f_up else ""

        hl = "ru" if str(args.hl).lower().startswith("ru") else "en"
        if img_url:
            enc = urllib.parse.quote(img_url, safe="")
            if args.engine == "yandex":
                target_url = f"https://yandex.com/images/search?rpt=imageview&url={enc}"
            elif args.engine == "bing":
                target_url = f"https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:{enc}"
            else:
                target_url = f"https://lens.google.com/uploadbyurl?url={enc}&hl={hl}"
            method = "upload"
        else:
            copy_image_to_clipboard(crop_png if os.path.exists(crop_png) else crop_jpg)
            target_url = {
                "yandex": "https://yandex.com/images/",
                "bing": "https://www.bing.com/visualsearch",
            }.get(args.engine, "https://lens.google.com/")
            method = "clipboard"

        sel_cx = args.sel_cx if args.sel_cx >= 0.0 else (args.rx + args.rw * 0.5)
        open_floating_app_window(target_url, args.profile_dir, sel_cx=sel_cx, screen_name=args.screen)
        out_json({"ok": True, "kind": "visual", "url": target_url, "method": method})
        return 0


def cmd_ocr_crop(args):
    """Fast crop + upscaled tesseract OCR (with automatic QR fallback)."""
    if not args.source or not os.path.exists(args.source):
        out_json({"ok": False, "code": "no_source", "error": "Frozen capture image not found."})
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
        txt = run_ocr(crop_png, args.lang)
        if not txt:
            qval = run_qr(crop_png)
            if qval:
                out_json({"ok": True, "kind": "qr", "text": qval})
                return 0
            out_json({"ok": False, "code": "empty_ocr", "error": "No text found in the selected area."})
            return 1
        out_json({"ok": True, "kind": args.mode, "text": txt})
        return 0


def cmd_open_app(url, profile_dir="", sel_cx=-1.0, screen_name=""):
    ok = open_floating_app_window(url, profile_dir, sel_cx=sel_cx, screen_name=screen_name)
    out_json({"ok": ok})
    return 0 if ok else 1


def cmd_copy_image(img_path):
    ok = copy_image_to_clipboard(img_path)
    out_json({"ok": ok})
    return 0 if ok else 1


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
    gr = subprocess.run([grim, "-g", sl.stdout.strip(), dst_png], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=10)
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
            txt = run_ocr(crop_png, args.lang)
            if not txt:
                qval = run_qr(crop_png)
                if qval:
                    out_json({"ok": True, "kind": "qr", "text": qval})
                    return 0
                out_json({"ok": False, "code": "empty_ocr", "error": "No text found."})
                return 1
            out_json({"ok": True, "kind": args.mode, "text": txt})
            return 0
        # visual slurp
        img_url = upload_catbox_for_handoff(crop_png) if args.allow_upload else ""
        if img_url:
            enc = urllib.parse.quote(img_url, safe="")
            out_json({"ok": True, "kind": "visual", "url": f"https://lens.google.com/uploadbyurl?url={enc}", "method": "upload"})
            return 0
        copy_image_to_clipboard(crop_png)
        out_json({"ok": True, "kind": "visual", "url": "https://lens.google.com/", "method": "clipboard"})
        return 0


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("langs")

    p_fr = sub.add_parser("freeze")
    p_fr.add_argument("out_dir")
    p_fr.add_argument("outputs", nargs="*")

    p_wd = sub.add_parser("words")
    p_wd.add_argument("source")
    p_wd.add_argument("--lang", default="eng")

    p_an = sub.add_parser("analyze")
    p_an.add_argument("--lang", default="eng")
    p_an.add_argument("--source", required=True)
    p_an.add_argument("--crop-out", required=True)
    p_an.add_argument("--rx", type=float, required=True)
    p_an.add_argument("--ry", type=float, required=True)
    p_an.add_argument("--rw", type=float, required=True)
    p_an.add_argument("--rh", type=float, required=True)
    p_an.add_argument("--allow-network", action="store_true")

    p_st = sub.add_parser("search-text")
    p_st.add_argument("--query", required=True)

    p_ho = sub.add_parser("handoff")
    p_ho.add_argument("crop_path")
    p_ho.add_argument("--engine", default="lens")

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

    p_lh = sub.add_parser("lens-helper")
    p_lh.add_argument("--wm", default="")
    p_lh.add_argument("--ext-dir", required=True)
    p_lh.add_argument("--pid-file", default="")
    p_lh.add_argument("--sel-cx", type=float, default=-1.0)
    p_lh.add_argument("--screen", default="")
    p_lh.add_argument("--existing-ids", default="")

    p_oc = sub.add_parser("ocr-crop")
    p_oc.add_argument("--mode", choices=["ocr", "qr", "search_text"], default="ocr")
    p_oc.add_argument("--lang", default="eng")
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

    p_ci = sub.add_parser("copy-image")
    p_ci.add_argument("image")

    p_pr = sub.add_parser("process")
    p_pr.add_argument("--mode", choices=["ocr", "qr", "search_text", "visual"], required=True)
    p_pr.add_argument("--lang", default="eng")
    p_pr.add_argument("--slurp", action="store_true")
    p_pr.add_argument("--allow-upload", action="store_true")

    args = parser.parse_args()
    if args.cmd == "langs":
        return cmd_langs()
    if args.cmd == "freeze":
        return cmd_freeze(args.out_dir, args.outputs)
    if args.cmd == "words":
        return cmd_words(args.source, args.lang)
    if args.cmd == "analyze":
        return cmd_analyze(args)
    if args.cmd == "search-text":
        return cmd_search_text(args.query)
    if args.cmd == "handoff":
        return cmd_handoff(args.crop_path, args.engine)
    if args.cmd == "lens-popup":
        return cmd_lens_popup(args)
    if args.cmd == "lens-helper":
        return cmd_lens_helper(args)
    if args.cmd == "ocr-crop":
        return cmd_ocr_crop(args)
    if args.cmd == "open-app":
        return cmd_open_app(args.url, args.profile_dir, sel_cx=args.sel_cx, screen_name=args.screen)
    if args.cmd == "copy-image":
        return cmd_copy_image(args.image)
    if args.cmd == "process":
        return cmd_process_slurp(args)
    return 1


if __name__ == "__main__":
    sys.exit(main())
