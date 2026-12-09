#!/usr/bin/env python3
"""Builds DiscForge/Resources/Localizable.xcstrings from the Android i18n Kotlin sources.

Usage: python3 Tools/generate_localizations.py <android i18n dir> [output.xcstrings]

English text (the value used by the Android app) becomes the catalog key, so every SwiftUI
`Text("English text")` literal that matches an Android English string is localized.
Interpolated strings and strings containing '%' are skipped (they need hand-made format keys).
"""
import json
import re
import sys
from pathlib import Path

LANG_CODES = {
    "French": "fr", "German": "de", "Spanish": "es", "Portuguese": "pt", "Dutch": "nl",
    "Polish": "pl", "Finnish": "fi", "Russian": "ru", "Turkish": "tr", "Italian": "it",
    "Ukrainian": "uk", "Czech": "cs", "Swedish": "sv", "Greek": "el", "Arabic": "ar",
    "ChineseSimplified": "zh-Hans", "ChineseTraditional": "zh-Hant", "Hindi": "hi",
    "Indonesian": "id", "Malay": "ms", "Japanese": "ja", "Korean": "ko",
    "Vietnamese": "vi", "Thai": "th", "Filipino": "fil",
}

ESC = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "$": "$", "'": "'"}
STR = r'"((?:[^"\\]|\\.)*)"'
FIELD = re.compile(r'^\s*(?:val\s+)?(\w+)\s*(?::\s*String\s*)?=\s*' + STR + r'\s*,?\s*(?://.*)?$')
TEMPLATE_ID = re.compile(r'DiscTemplateId\.(\w+)\s+to\s+LocalizedTemplateText\(')
BLOCK = re.compile(r'^val (\w+?)(Author|Template)?Strings\s*=\s*(\w+)(?:\.copy)?\(')


def unescape(raw):
    if "${" in raw or re.search(r'\$\w', raw):
        return None
    out, i = [], 0
    while i < len(raw):
        c = raw[i]
        if c == "\\" and i + 1 < len(raw):
            n = raw[i + 1]
            if n == "u" and i + 5 < len(raw) + 0:
                try:
                    out.append(chr(int(raw[i + 2:i + 6], 16)))
                    i += 6
                    continue
                except ValueError:
                    return None
            out.append(ESC.get(n, n))
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def parse_blocks(text, kind_suffix):
    """Returns {block_name: (parent_name, {key: value})}."""
    blocks, cur, tid = {}, None, ""
    for line in text.splitlines():
        m = BLOCK.match(line)
        if m:
            name = m.group(1) + (m.group(2) or "")
            cur = {}
            blocks[name] = (m.group(3), cur)
            tid = ""
            continue
        if cur is None:
            continue
        tm = TEMPLATE_ID.search(line)
        if tm:
            tid = tm.group(1) + "."
            continue
        fm = FIELD.match(line)
        if fm:
            v = unescape(fm.group(2))
            if v is not None:
                cur[tid + fm.group(1)] = v
    return blocks


def parse_author_defaults(text):
    m = re.search(r'data class AuthorExtendedStrings\((.*?)\n\)', text, re.S)
    res = {}
    if m:
        for line in m.group(1).splitlines():
            fm = FIELD.match(line)
            if fm:
                v = unescape(fm.group(2))
                if v is not None:
                    res[fm.group(1)] = v
    return res


def main():
    src = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("DiscForge/Resources/Localizable.xcstrings")
    texts = {p.name: p.read_text(encoding="utf-8") for p in src.glob("*.kt")}

    ui_blocks, author_blocks, tmpl_blocks = {}, {}, {}
    for name, t in texts.items():
        for bname, val in parse_blocks(t, "").items():
            if name.startswith("AuthorStrings"):
                author_blocks[bname.replace("Author", "")] = val
            elif name.startswith("TemplateStrings"):
                tmpl_blocks[bname.replace("Template", "")] = val
            elif name.startswith("Strings"):
                ui_blocks[bname] = val

    english = {}
    english.update({"ui." + k: v for k, v in ui_blocks.get("English", ("", {}))[1].items()})
    english.update({"author." + k: v for k, v in parse_author_defaults(texts["AppLanguage.kt"]).items()})
    english.update({"tmpl." + k: v for k, v in tmpl_blocks.get("English", ("", {}))[1].items()})

    def resolve(blocks, name, seen=()):
        if name not in blocks or name in seen:
            return {}
        parent, own = blocks[name]
        base = resolve(blocks, parent, seen + (name,)) if parent.endswith("Strings") is False and parent in blocks else {}
        merged = dict(base)
        merged.update(own)
        return merged

    catalog = {}
    for lang, code in LANG_CODES.items():
        merged = {}
        for prefix, blocks in (("ui.", ui_blocks), ("author.", author_blocks), ("tmpl.", tmpl_blocks)):
            for k, v in resolve(blocks, lang).items():
                merged[prefix + k] = v
        for key, en in english.items():
            tr = merged.get(key)
            if not tr or tr == en or "%" in en or "%" in tr or not en.strip():
                continue
            entry = catalog.setdefault(en, {})
            entry.setdefault(code, tr)  # first translation wins for identical English text

    doc = {
        "sourceLanguage": "en",
        "version": "1.0",
        "strings": {
            en: {
                "extractionState": "manual",
                "localizations": {c: {"stringUnit": {"state": "translated", "value": v}} for c, v in sorted(tr.items())},
            }
            for en, tr in sorted(catalog.items())
        },
    }
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    langs = {c for tr in catalog.values() for c in tr}
    print(f"{len(catalog)} strings, {len(langs)} languages -> {out}")


if __name__ == "__main__":
    main()
          
