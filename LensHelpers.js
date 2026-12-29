.pragma library

function isHttpUrl(text) {
    var s = String(text || "").trim();
    return /^https?:\/\/[^\s]+$/i.test(s);
}

function buildTextSearchUrl(engine, query) {
    var q = encodeURIComponent(String(query || "").trim());
    if (engine === "duckduckgo") return "https://duckduckgo.com/?q=" + q;
    if (engine === "yandex") return "https://yandex.com/search/?text=" + q;
    return "https://www.google.com/search?q=" + q;
}

function buildVisualHomeUrl(engine) {
    if (engine === "yandex") return "https://yandex.com/images/";
    if (engine === "bing") return "https://www.bing.com/visualsearch";
    return "https://lens.google.com/";
}

function buildVisualSearchUrl(engine, imageUrl) {
    var u = encodeURIComponent(String(imageUrl || "").trim());
    if (engine === "yandex") return "https://yandex.com/images/search?rpt=imageview&url=" + u;
    if (engine === "bing") return "https://www.bing.com/images/search?view=detailv2&iss=sbi&form=SBIVSP&q=imgurl:" + u;
    return "https://lens.google.com/uploadbyurl?url=" + u;
}

function engineLabel(engine) {
    if (engine === "yandex") return "Yandex Images";
    if (engine === "bing") return "Bing Visual";
    return "Google Lens";
}

function langLabel(code) {
    var c = String(code || "eng").trim();
    var map = {
        "eng": "EN",
        "rus": "RU",
        "ukr": "UK",
        "deu": "DE",
        "fra": "FR",
        "spa": "ES",
        "ita": "IT",
        "jpn": "JA",
        "chi_sim": "ZH",
        "kor": "KO",
        "eng+rus": "EN+RU",
        "rus+eng": "RU+EN"
    };
    return map[c] || c.toUpperCase();
}

function previewText(text, maxLen) {
    var limit = maxLen || 110;
    var s = String(text || "").replace(/\s+/g, " ").trim();
    if (s.length <= limit) return s;
    return s.slice(0, limit - 1) + "…";
}

function modeIcon(kind) {
    if (kind === "qr") return "󰐲";
    if (kind === "visual") return "󰋯";
    if (kind === "search_text") return "󰍉";
    return "󰊄";
}
