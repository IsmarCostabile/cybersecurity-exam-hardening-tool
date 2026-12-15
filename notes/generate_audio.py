#!/usr/bin/env python3
"""
Generate synced neural audiobook MP3s and metadata manifests for all CySec P1 HTML notes.

Usage:
  python3 notes/generate_audio.py --dry-run                 # preview extracted scripts & stats
  python3 notes/generate_audio.py                           # generate audio for all lectures
  python3 notes/generate_audio.py --only 01_terminologia    # generate audio for one lecture
  python3 notes/generate_audio.py --voice en-US-BrianMultilingualNeural

Outputs:
  notes/audio/<slug>.mp3       - Seamless mono 48kbps MP3 audiobook for each lecture
  notes/audio/<slug>.meta.js   - Exact per-segment timestamps & section map (file:// compatible)
  notes/audio/playlist.js      - Duration & metadata index for index.html
  Annotates each lecture HTML with data-seg="N" attributes and loads reader.js.
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional, Tuple

from bs4 import BeautifulSoup, NavigableString, Tag

NOTES_DIR = Path(__file__).resolve().parent
AUDIO_DIR = NOTES_DIR / "audio"
CACHE_DIR = Path(tempfile.gettempdir()) / "cysec_tts_cache"
MODEL_DIR = Path(tempfile.gettempdir()) / "tts-models"
DEFAULT_VOICE = "am_michael"
DEFAULT_EDGE_VOICE = "en-US-AndrewMultilingualNeural"
SAMPLE_RATE = 24000
BYTES_PER_SEC = SAMPLE_RATE * 2  # 16-bit mono PCM (s16le)


@dataclass
class Segment:
    id: int
    kind: str  # intro, tldr, heading, prose, list, box, table, code, figure, quiz-q, quiz-a
    text: str
    section_id: str
    section_title: str
    pause_before_ms: int = 240
    pause_after_ms: int = 220
    start: float = 0.0
    end: float = 0.0


# ---------------------------------------------------------------------------
# Text normalization for natural lecture speech
# ---------------------------------------------------------------------------

def render_inline_html(node: Tag | NavigableString) -> str:
    """Convert an HTML fragment into clean, speech-friendly text before regex polishing."""
    if isinstance(node, NavigableString):
        return str(node)
    if not isinstance(node, Tag):
        return ""
    if node.name in ("svg", "script", "style"):
        return ""
    if node.name == "br":
        return ". "
    if node.name == "sup":
        inner = "".join(render_inline_html(c) for c in node.children).strip()
        if not inner:
            return ""
        # Footnote or exponent? In these notes, <sup> is always exponent (2^n, g^RA)
        return f" to the power of {inner} "
    if node.name == "sub":
        inner = "".join(render_inline_html(c) for c in node.children).strip()
        if not inner:
            return ""
        return f" {inner}"
    if node.name == "pre":
        return " (see the example on screen) "
    if node.name == "code":
        inner = node.get_text(" ", strip=True)
        return f" {clean_inline_code(inner)} "
    return "".join(render_inline_html(c) for c in node.children)


def clean_inline_code(code: str) -> str:
    """Make short inline code snippets pronounceable without reading raw punctuation."""
    s = code.strip()
    if not s:
        return ""
    # Common SQL/shell/symbol snippets
    s = s.replace("-- ", "double dash comment ")
    s = s.replace("1=1", "1 equals 1").replace("1=0", "1 equals 0")
    s = s.replace("->", " arrow ").replace("=>", " arrow ")
    s = s.replace("!=", " not equal to ").replace("==", " equals ")
    s = s.replace("<=", " less than or equal to ").replace(">=", " greater than or equal to ")
    s = s.replace("&&", " and ").replace("||", " or ")
    s = s.replace("r-x", "read and execute").replace("rwx", "read, write, and execute")
    s = s.replace("rw-", "read and write").replace("r--", "read only")
    s = s.replace("/*", "").replace("*/", "")
    # Replace underscores in identifiers with spaces for smooth speech (e.g., information_schema -> information schema)
    s = re.sub(r"(?<=[A-Za-z0-9])_(?=[A-Za-z0-9])", " ", s)
    # Strip trailing empty parens on function names: sleep() -> sleep, DATABASE() -> DATABASE
    s = re.sub(r"\(\)", "", s)
    return s


def clean_speech_text(raw: str) -> str:
    """Normalize symbols, abbreviations, and punctuation for natural spoken English."""
    s = raw
    # Strip box-drawing & decorative characters
    s = re.sub(r"[─│└┘═▶◀⟨⟩‖]+", " ", s)
    # Number ranges with en-dash (e.g. 224–512, 17–18, 5–7)
    s = re.sub(r"(\d+)\s*[–-]\s*(\d+)", r"\1 to \2", s)
    # Arrows & math symbols
    replacements = [
        ("→", " to "),
        ("←", " from "),
        ("↔", " and "),
        ("↓", ", down to "),
        ("≠", " is not equal to "),
        ("≈", " approximately "),
        ("≥", " greater than or equal to "),
        ("≤", " less than or equal to "),
        ("⊆", " is a subset of "),
        ("≡", " is equivalent to "),
        ("⊕", " XOR "),
        ("×", " times "),
        ("÷", " divided by "),
        ("½", " one half "),
        ("√", " square root of "),
        ("−", " minus "),
        ("′", " prime"),
        ("€", " euros"),
        ("✓", " yes"),
        ("…", "..."),
        ("·", ", "),
        ("—", " — "),
        ("–", ", "),
        (" + ", " plus "),
        (" = ", " equals "),
        (" < ", " is weaker than "),
        (" > ", " is greater than "),
        (" & ", " and "),
        ("TL;DR", "Summary"),
        ("C/C++", "C and C plus plus"),
        ("C++", "C plus plus"),
        ("hw/sw", "hardware or software"),
        ("CIA+", "CIA plus"),
        ("w.r.t.", "with respect to"),
        ("a.k.a.", "also known as"),
        ("e.g.", "for example,"),
        ("i.e.", "that is,"),
        ("vs.", "versus"),
        ("etc.", "and so on."),
        ("k=", "k equals "),
        ("n=", "n equals "),
        ("f × I", "frequency times impact"),
        ("P = ", "P equals "),
    ]
    for old, new in replacements:
        s = s.replace(old, new)

    # Word-boundary expansions
    s = re.sub(r"\biff\b", "if and only if", s)
    s = re.sub(r"\bvs\b", "versus", s)
    s = re.sub(r"\bMitM\b", "man in the middle", s)
    s = re.sub(r"\bDoS\b", "denial of service", s)
    s = re.sub(r"\bDDoS\b", "distributed denial of service", s)
    s = re.sub(r"\bOS\b", "operating system", s)
    s = re.sub(r"\bDB\b", "database", s)
    s = re.sub(r"\bDBs\b", "databases", s)
    s = re.sub(r"\bRP\b", "return pointer", s)
    s = re.sub(r"\bRPs\b", "return pointers", s)
    s = re.sub(r"\bL1/L2\b", "layer 1 and layer 2", s)
    s = re.sub(r"\bL2\b", "layer 2", s)
    s = re.sub(r"\bL3\b", "layer 3", s)
    s = re.sub(r"\bL4\b", "layer 4", s)
    s = re.sub(r"\bL7\b", "layer 7", s)

    # Slashes between normal words (e.g. "intrusion/incident" -> "intrusion or incident"),
    # while leaving Unix paths like /etc/passwd or /dev/random intact.
    def _slash_sub(m: re.Match) -> str:
        tok = m.group(0)
        if tok.startswith("/") or "://" in tok:
            return tok
        return re.sub(r"(?<=[A-Za-z])/(?=[A-Za-z])", " or ", tok)

    s = re.sub(r"\S+/\S+", _slash_sub, s)

    # Collapse whitespace and tidy punctuation
    s = re.sub(r"\s+", " ", s).strip()
    s = re.sub(r"\s+([,.;:!?])", r"\1", s)
    s = re.sub(r",\s*,+", ",", s)
    s = re.sub(r"\.\s*\.+", ".", s)
    s = re.sub(r"^\s*[,;:]\s*", "", s)

    if s and s[-1] not in ".?!:":
        s += "."
    return s


def describe_code_block(pre: Tag) -> str:
    """Create a concise, lecture-friendly spoken signpost for a <pre> block."""
    raw = pre.get_text()
    lines = [ln.strip() for ln in raw.splitlines() if ln.strip()]
    is_diagram = any(ch in raw for ch in ("──", "▶", "◀", "└", "│", "═"))
    # Look for a descriptive comment on the first line
    first_comment = ""
    if lines:
        m = re.match(r"^(?://|--|#|/\*)\s*(.+?)(?:\*/)?$", lines[0])
        if m:
            cand = m.group(1).strip()
            if 3 <= len(cand) <= 85 and not re.search(r"[;{}<>]", cand):
                first_comment = clean_speech_text(cand).rstrip(".")
    if is_diagram:
        if first_comment:
            return f"Diagram on screen: {first_comment}."
        return "See the diagram on screen."
    if first_comment:
        return f"Code example on screen: {first_comment}."
    return "See the code example on screen."


def describe_figure(fig: Tag) -> str:
    cap = fig.find("figcaption")
    svg = fig.find("svg")
    text = ""
    if cap:
        text = clean_speech_text(render_inline_html(cap))
    elif svg and svg.get("aria-label"):
        text = clean_speech_text(svg["aria-label"])
    else:
        text = "See the diagram on screen."
    if text and not text.lower().startswith("diagram"):
        return f"Diagram: {text}"
    return text


def describe_table_row(headers: List[str], tr: Tag, single_row_comparison: bool) -> str:
    cells = tr.find_all(["td", "th"], recursive=False)
    cell_texts = []
    for td in cells:
        # Handle lists inside a cell cleanly
        if td.find(["ul", "ol"]):
            parts = []
            for child in td.children:
                if isinstance(child, NavigableString):
                    t = str(child).strip()
                    if t:
                        parts.append(t)
                elif isinstance(child, Tag):
                    if child.name in ("ul", "ol"):
                        items = [render_inline_html(li).strip().rstrip(".;") for li in child.find_all("li", recursive=False)]
                        items = [x for x in items if x]
                        if items:
                            parts.append("; ".join(items))
                    else:
                        t = render_inline_html(child).strip()
                        if t:
                            parts.append(t)
            cell_texts.append(" ".join(parts))
        else:
            cell_texts.append(render_inline_html(td).strip())

    # Skip rows that are entirely empty or only code placeholders
    non_empty = [c for c in cell_texts if c.strip()]
    if not non_empty:
        return ""

    parts: List[str] = []
    if single_row_comparison:
        for i, val in enumerate(cell_texts):
            val_clean = val.strip().rstrip(".")
            if not val_clean:
                continue
            hdr = headers[i].strip() if i < len(headers) else ""
            if hdr:
                parts.append(f"{hdr}: {val_clean}.")
            else:
                parts.append(f"{val_clean}.")
    else:
        for i, val in enumerate(cell_texts):
            val_clean = val.strip().rstrip(".")
            if not val_clean:
                continue
            hdr = headers[i].strip() if i < len(headers) else ""
            if i == 0:
                parts.append(f"{val_clean}.")
            elif hdr:
                parts.append(f"{hdr}: {val_clean}.")
            else:
                parts.append(f"{val_clean}.")

    return clean_speech_text(" ".join(parts))


# ---------------------------------------------------------------------------
# HTML extraction + data-seg annotation
# ---------------------------------------------------------------------------

def extract_and_annotate(html_path: Path, write_html: bool = False) -> Tuple[List[Segment], str]:
    """
    Parse a lecture HTML file, extract ordered speech segments, and optionally
    annotate the HTML with data-seg attributes + reader.js script tags.
    Returns (segments, lecture_title).
    """
    original = html_path.read_text(encoding="utf-8")
    soup = BeautifulSoup(original, "lxml")

    # Clean up any previous annotations so this script is 100% idempotent
    for el in soup.find_all(attrs={"data-seg": True}):
        del el["data-seg"]
    for el in soup.find_all(attrs={"data-seg-kind": True}):
        del el["data-seg-kind"]
    for sc in soup.find_all("script", attrs={"data-cysec-audio": True}):
        sc.decompose()

    main = soup.find("main")
    if not main:
        return [], html_path.stem

    segments: List[Segment] = []
    current_sec_id = "top"
    current_sec_title = "Introduction"
    lecture_title = html_path.stem

    def add_seg(
        el_or_els: Tag | List[Tag],
        kind: str,
        text: str,
        pause_before_ms: int = 240,
        pause_after_ms: int = 220,
    ) -> None:
        cleaned = text.strip()
        if not cleaned or cleaned in (".", "..", "..."):
            return
        seg_id = len(segments)
        els = el_or_els if isinstance(el_or_els, list) else [el_or_els]
        for e in els:
            e["data-seg"] = str(seg_id)
            e["data-seg-kind"] = kind
        segments.append(
            Segment(
                id=seg_id,
                kind=kind,
                text=cleaned,
                section_id=current_sec_id,
                section_title=current_sec_title,
                pause_before_ms=pause_before_ms,
                pause_after_ms=pause_after_ms,
            )
        )

    def render_box_or_tldr(container: Tag, default_lead: Optional[str] = None) -> str:
        """Render a .tldr or .box cleanly: preserve inline flow, break only on block children."""
        parts: List[str] = []
        inline_buf: List[str] = []

        def flush_inline() -> None:
            txt = "".join(inline_buf).strip()
            inline_buf.clear()
            if txt:
                if txt[-1] not in ".?!:":
                    txt += "."
                parts.append(txt)

        first_b_seen = False
        for child in container.children:
            if isinstance(child, NavigableString):
                inline_buf.append(str(child))
            elif isinstance(child, Tag):
                if child.name == "b" and not first_b_seen and not parts and not "".join(inline_buf).strip():
                    first_b_seen = True
                    lbl = default_lead if default_lead else render_inline_html(child).strip().rstrip(".:")
                    if lbl:
                        parts.append(lbl + ".")
                elif child.name in ("p", "div", "blockquote"):
                    flush_inline()
                    t = render_inline_html(child).strip()
                    if t:
                        if t[-1] not in ".?!:":
                            t += "."
                        parts.append(t)
                elif child.name in ("ul", "ol"):
                    flush_inline()
                    for li in child.find_all("li", recursive=False):
                        t = render_inline_html(li).strip()
                        if t:
                            if t[-1] not in ".?!:":
                                t += "."
                            parts.append(t)
                else:
                    inline_buf.append(render_inline_html(child))
        flush_inline()
        return clean_speech_text(" ".join(parts))

    def handle_box(box: Tag) -> None:
        has_special = bool(box.find("pre") or box.find("table"))
        if not has_special:
            add_seg(box, "box", render_box_or_tldr(box), pause_before_ms=320, pause_after_ms=320)
        else:
            # Split box children so embedded <pre> or <table> remain individually toggleable
            buf_text: List[str] = []
            buf_el: Optional[Tag] = None
            for child in box.children:
                if isinstance(child, NavigableString):
                    t = str(child).strip()
                    if t:
                        buf_text.append(t)
                elif isinstance(child, Tag):
                    if child.name == "b" and not buf_text:
                        buf_text.append(render_inline_html(child).strip().rstrip(".:") + ".")
                        buf_el = child
                    elif child.name == "pre":
                        if buf_text and buf_el:
                            add_seg(buf_el, "box", clean_speech_text(" ".join(buf_text)), 260, 220)
                            buf_text, buf_el = [], None
                        add_seg(child, "code", describe_code_block(child), 220, 220)
                    elif child.name == "div" and "tbl" in child.get("class", []):
                        if buf_text and buf_el:
                            add_seg(buf_el, "box", clean_speech_text(" ".join(buf_text)), 260, 220)
                            buf_text, buf_el = [], None
                        handle_table(child)
                    elif child.name in ("ul", "ol"):
                        if buf_text and buf_el:
                            add_seg(buf_el, "box", clean_speech_text(" ".join(buf_text)), 260, 200)
                            buf_text, buf_el = [], None
                        for li in child.find_all("li", recursive=False):
                            add_seg(li, "list", clean_speech_text(render_inline_html(li)), 180, 180)
                    else:
                        if buf_text:
                            t = " ".join(buf_text) + " " + render_inline_html(child)
                            add_seg(child, "box", clean_speech_text(t), 260, 220)
                            buf_text, buf_el = [], None
                        else:
                            add_seg(child, "box", clean_speech_text(render_inline_html(child)), 220, 220)
            if buf_text and buf_el:
                add_seg(buf_el, "box", clean_speech_text(" ".join(buf_text)), 240, 240)

    def handle_table(tbl_wrap: Tag) -> None:
        table = tbl_wrap.find("table")
        if not table:
            return
        headers: List[str] = []
        thead = table.find("thead")
        if thead:
            first_tr = thead.find("tr")
            if first_tr:
                headers = [clean_speech_text(render_inline_html(th)).rstrip(".") for th in first_tr.find_all(["th", "td"], recursive=False)]
        tbody = table.find("tbody") or table
        rows = tbody.find_all("tr", recursive=False)
        if not thead and rows:
            # Check if first row is header row
            if rows[0].find("th"):
                headers = [clean_speech_text(render_inline_html(th)).rstrip(".") for th in rows[0].find_all(["th", "td"], recursive=False)]
                rows = rows[1:]
        single_row_comp = len(rows) == 1 and len(headers) >= 2 and all(h for h in headers)
        for tr in rows:
            row_text = describe_table_row(headers, tr, single_row_comp)
            if row_text:
                add_seg(tr, "table", row_text, pause_before_ms=220, pause_after_ms=240)

    def handle_quiz(quiz_div: Tag) -> None:
        q_num = 0
        for det in quiz_div.find_all("details", recursive=False):
            q_num += 1
            summary = det.find("summary", recursive=False)
            answer_div = det.find("div", recursive=False)
            if summary:
                q_text = clean_speech_text(render_inline_html(summary))
                add_seg(summary, "quiz-q", f"Question {q_num}: {q_text}", pause_before_ms=420, pause_after_ms=500)
            if answer_div:
                a_text = clean_speech_text(render_inline_html(answer_div))
                add_seg(answer_div, "quiz-a", f"Answer: {a_text}", pause_before_ms=220, pause_after_ms=420)

    # Walk direct children of <main>
    for child in main.children:
        if not isinstance(child, Tag):
            continue
        classes = child.get("class", [])

        if child.name == "div" and "pager" in classes:
            continue

        if child.name == "header" and "lecture-head" in classes:
            kicker_el = child.find(class_="kicker")
            h1_el = child.find("h1")
            kicker = clean_speech_text(render_inline_html(kicker_el)).rstrip(".") if kicker_el else ""
            h1 = clean_speech_text(render_inline_html(h1_el)).rstrip(".") if h1_el else ""
            lecture_title = h1_el.get_text(" ", strip=True) if h1_el else html_path.stem
            current_sec_title = lecture_title
            intro = f"{kicker}. {h1}." if kicker and h1 else (h1 + "." if h1 else kicker + ".")
            add_seg(child, "intro", intro, pause_before_ms=120, pause_after_ms=550)

        elif child.name == "div" and "tldr" in classes:
            add_seg(child, "tldr", render_box_or_tldr(child, default_lead="Key summary"), pause_before_ms=300, pause_after_ms=500)

        elif child.name == "h2":
            current_sec_id = child.get("id") or f"sec-{len(segments)}"
            current_sec_title = child.get_text(" ", strip=True)
            txt = clean_speech_text(render_inline_html(child))
            add_seg(child, "heading", txt, pause_before_ms=600, pause_after_ms=340)

        elif child.name in ("h3", "h4"):
            txt = clean_speech_text(render_inline_html(child))
            add_seg(child, "heading", txt, pause_before_ms=400, pause_after_ms=260)

        elif child.name in ("p", "blockquote"):
            txt = clean_speech_text(render_inline_html(child))
            add_seg(child, "prose", txt, pause_before_ms=220, pause_after_ms=240)

        elif child.name in ("ul", "ol"):
            for li in child.find_all("li", recursive=False):
                txt = clean_speech_text(render_inline_html(li))
                add_seg(li, "list", txt, pause_before_ms=170, pause_after_ms=190)

        elif child.name == "dl":
            # Pair each <dt> with following <dd>(s)
            dts_dds = [c for c in child.children if isinstance(c, Tag) and c.name in ("dt", "dd")]
            i = 0
            while i < len(dts_dds):
                if dts_dds[i].name == "dt":
                    dt_el = dts_dds[i]
                    paired = [dt_el]
                    term = render_inline_html(dt_el).strip().rstrip(":.")
                    defs = []
                    i += 1
                    while i < len(dts_dds) and dts_dds[i].name == "dd":
                        paired.append(dts_dds[i])
                        defs.append(render_inline_html(dts_dds[i]).strip().rstrip("."))
                        i += 1
                    text = clean_speech_text(f"{term}: {'. '.join(defs)}.")
                    add_seg(paired, "prose", text, pause_before_ms=220, pause_after_ms=240)
                else:
                    i += 1

        elif child.name == "div" and "box" in classes:
            handle_box(child)

        elif child.name == "div" and "tbl" in classes:
            handle_table(child)

        elif child.name == "pre":
            add_seg(child, "code", describe_code_block(child), pause_before_ms=220, pause_after_ms=260)

        elif child.name == "figure":
            add_seg(child, "figure", describe_figure(child), pause_before_ms=280, pause_after_ms=300)

        elif child.name == "div" and "quiz" in classes:
            handle_quiz(child)

    if write_html:
        slug = html_path.stem
        body = soup.find("body")
        if body:
            meta_tag = soup.new_tag("script", src=f"audio/{slug}.meta.js")
            meta_tag["data-cysec-audio"] = "meta"
            reader_tag = soup.new_tag("script", src="reader.js", defer="")
            reader_tag["data-cysec-audio"] = "reader"
            body.append("\n")
            body.append(meta_tag)
            body.append("\n")
            body.append(reader_tag)
            body.append("\n")
        # Preserve clean HTML formatting
        html_out = str(soup)
        # Ensure lowercase <!doctype html>
        html_out = re.sub(r"^<!DOCTYPE html>", "<!doctype html>", html_out)
        html_path.write_text(html_out, encoding="utf-8")

    return segments, lecture_title


# ---------------------------------------------------------------------------
# TTS synthesis with exact PCM-level timestamping
# ---------------------------------------------------------------------------

def mp3_bytes_to_pcm(mp3_bytes: bytes) -> bytes:
    """Decode MP3 bytes to 24kHz 16-bit mono PCM using ffmpeg."""
    proc = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "mp3",
            "-i",
            "pipe:0",
            "-ar",
            str(SAMPLE_RATE),
            "-ac",
            "1",
            "-f",
            "s16le",
            "pipe:1",
        ],
        input=mp3_bytes,
        capture_output=True,
        check=True,
    )
    return proc.stdout


def trim_pcm_silence(pcm: bytes, threshold: int = 180, keep_ms: int = 35) -> bytes:
    """Trim excessive leading/trailing digital silence from an edge-tts clip for crisp pacing."""
    import array

    samples = array.array("h")
    samples.frombytes(pcm)
    n = len(samples)
    if n == 0:
        return pcm
    first = 0
    while first < n and abs(samples[first]) < threshold:
        first += 1
    last = n - 1
    while last > first and abs(samples[last]) < threshold:
        last -= 1
    if first >= last:
        return pcm
    pad = int(SAMPLE_RATE * keep_ms / 1000)
    start = max(0, first - pad)
    end = min(n, last + pad)
    return samples[start:end].tobytes()


def encode_pcm_to_mp3(pcm_path: Path, mp3_path: Path) -> None:
    """Encode raw 24kHz mono PCM into a crisp, compact 48kbps mono MP3."""
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "s16le",
            "-ar",
            str(SAMPLE_RATE),
            "-ac",
            "1",
            "-i",
            str(pcm_path),
            "-codec:a",
            "libmp3lame",
            "-b:a",
            "48k",
            "-ar",
            str(SAMPLE_RATE),
            "-ac",
            "1",
            str(mp3_path),
        ],
        check=True,
    )


# ---------------------------------------------------------------------------
# Local Kokoro ONNX synthesis (fast, studio-grade, 100% offline)
# ---------------------------------------------------------------------------

_WORKER_KOKORO = None


def _init_kokoro_worker(model_path: str, voices_path: str, intra_threads: int) -> None:
    global _WORKER_KOKORO
    import onnxruntime as ort
    from kokoro_onnx import Kokoro

    sess_opts = ort.SessionOptions()
    sess_opts.intra_op_num_threads = intra_threads
    sess_opts.inter_op_num_threads = 1
    sess_opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL

    kokoro = Kokoro(model_path, voices_path)
    # Re-create ONNX session with tuned thread count so multiprocessing doesn't oversubscribe CPU
    kokoro.sess = ort.InferenceSession(model_path, sess_options=sess_opts, providers=["CPUExecutionProvider"])
    _WORKER_KOKORO = kokoro


def split_long_text(text: str, max_chars: int = 320) -> List[str]:
    """Split long paragraphs on sentence boundaries to stay well within Kokoro's phoneme window."""
    if len(text) <= max_chars:
        return [text]
    sentences = re.split(r"(?<=[.?!;:])\s+", text)
    chunks: List[str] = []
    cur = ""
    for sent in sentences:
        if not sent:
            continue
        if len(cur) + len(sent) + 1 <= max_chars:
            cur = f"{cur} {sent}".strip()
        else:
            if cur:
                chunks.append(cur)
            if len(sent) <= max_chars:
                cur = sent
            else:
                # Hard split on commas/spaces if a single sentence is huge
                words = sent.split()
                cur = ""
                for w in words:
                    if len(cur) + len(w) + 1 <= max_chars:
                        cur = f"{cur} {w}".strip()
                    else:
                        if cur:
                            chunks.append(cur)
                        cur = w
    if cur:
        chunks.append(cur)
    return chunks or [text]


def synthesize_segment_kokoro(text: str, voice: str, speed: float = 1.0) -> bytes:
    """Synthesize a segment with local Kokoro ONNX, returning 24kHz 16-bit mono PCM bytes."""
    import numpy as np

    assert _WORKER_KOKORO is not None
    pcm_parts: List[bytes] = []
    gap = b"\x00" * (int(SAMPLE_RATE * 0.14) * 2)
    chunks = split_long_text(text)
    for i, ch in enumerate(chunks):
        samples, sr = _WORKER_KOKORO.create(ch, voice=voice, speed=speed, lang="en-us")
        if sr != SAMPLE_RATE:
            raise RuntimeError(f"Unexpected sample rate {sr}")
        clipped = np.clip(samples, -1.0, 1.0)
        pcm = (clipped * 32767.0).astype("<i2").tobytes()
        pcm = trim_pcm_silence(pcm, threshold=180, keep_ms=35)
        if i > 0:
            pcm_parts.append(gap)
        pcm_parts.append(pcm)
    return b"".join(pcm_parts)


def generate_lecture_kokoro(html_path_str: str, voice: str, speed: float = 1.0) -> dict:
    t0 = time.time()
    html_path = Path(html_path_str)
    slug = html_path.stem
    segments, title = extract_and_annotate(html_path, write_html=True)
    if not segments:
        raise RuntimeError(f"No segments extracted from {html_path}")

    AUDIO_DIR.mkdir(parents=True, exist_ok=True)
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    pcm_path = CACHE_DIR / f"{slug}.pcm"
    mp3_path = AUDIO_DIR / f"{slug}.mp3"

    cursor_bytes = 0
    with open(pcm_path, "wb") as out:
        for seg in segments:
            lead_bytes = int(SAMPLE_RATE * seg.pause_before_ms / 1000) * 2
            if lead_bytes > 0:
                out.write(b"\x00" * lead_bytes)
                cursor_bytes += lead_bytes

            pcm = synthesize_segment_kokoro(seg.text, voice=voice, speed=speed)
            seg.start = round(cursor_bytes / BYTES_PER_SEC, 3)
            out.write(pcm)
            cursor_bytes += len(pcm)
            seg.end = round(cursor_bytes / BYTES_PER_SEC, 3)

            trail_bytes = int(SAMPLE_RATE * seg.pause_after_ms / 1000) * 2
            if trail_bytes > 0:
                out.write(b"\x00" * trail_bytes)
                cursor_bytes += trail_bytes

    total_duration = round(cursor_bytes / BYTES_PER_SEC, 3)
    encode_pcm_to_mp3(pcm_path, mp3_path)
    pcm_path.unlink(missing_ok=True)

    return _finalize_lecture_meta(html_path, slug, title, voice, segments, total_duration, mp3_path, time.time() - t0)


def _finalize_lecture_meta(
    html_path: Path,
    slug: str,
    title: str,
    voice: str,
    segments: List[Segment],
    total_duration: float,
    mp3_path: Path,
    elapsed: float,
) -> dict:
    chapters = []
    seen_sec = set()
    for seg in segments:
        if seg.section_id not in seen_sec:
            seen_sec.add(seg.section_id)
            chapters.append(
                {
                    "id": seg.section_id,
                    "title": seg.section_title,
                    "start": seg.start,
                    "segId": seg.id,
                }
            )

    meta = {
        "slug": slug,
        "title": title,
        "voice": voice,
        "audio": f"audio/{slug}.mp3",
        "duration": total_duration,
        "chapters": chapters,
        "segments": [
            {
                "id": s.id,
                "kind": s.kind,
                "sectionId": s.section_id,
                "start": s.start,
                "end": s.end,
            }
            for s in segments
        ],
    }

    meta_js = AUDIO_DIR / f"{slug}.meta.js"
    meta_js.write_text(
        f"window.__LECTURE_AUDIO__ = {json.dumps(meta, ensure_ascii=False, separators=(',', ':'))};\n",
        encoding="utf-8",
    )

    size_mb = mp3_path.stat().st_size / (1024 * 1024)
    print(
        f"[OK] {slug:30s}  {len(segments):3d} segs  "
        f"{int(total_duration//60):2d}m{int(total_duration%60):02d}s  "
        f"{size_mb:5.2f} MB  ({elapsed:.1f}s)",
        flush=True,
    )
    return {
        "slug": slug,
        "href": html_path.name,
        "title": title,
        "duration": total_duration,
        "segments": len(segments),
        "sizeBytes": mp3_path.stat().st_size,
    }


# ---------------------------------------------------------------------------
# Edge TTS synthesis (optional cloud engine)
# ---------------------------------------------------------------------------

async def synthesize_text(text: str, voice: str, sem: asyncio.Semaphore) -> bytes:
    """Synthesize a single text string via edge-tts with disk caching and retries."""
    import edge_tts

    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    key = hashlib.sha256(f"{voice}\0{text}".encode("utf-8")).hexdigest()[:24]
    cache_file = CACHE_DIR / f"{key}.mp3"
    if cache_file.exists() and cache_file.stat().st_size > 200:
        return cache_file.read_bytes()

    async with sem:
        last_err: Optional[Exception] = None
        for attempt in range(5):
            try:
                comm = edge_tts.Communicate(text, voice)
                buf = bytearray()
                async for chunk in comm.stream():
                    if chunk["type"] == "audio":
                        buf.extend(chunk["data"])
                if len(buf) < 100:
                    raise RuntimeError(f"Empty audio returned for: {text[:60]!r}")
                cache_file.write_bytes(bytes(buf))
                return bytes(buf)
            except Exception as exc:
                last_err = exc
                await asyncio.sleep(1.5 * (attempt + 1))
        raise RuntimeError(f"TTS failed after retries for {text[:60]!r}: {last_err}")


async def generate_lecture(html_path: Path, voice: str, concurrency: int) -> dict:
    t0 = time.time()
    slug = html_path.stem
    segments, title = extract_and_annotate(html_path, write_html=True)
    if not segments:
        raise RuntimeError(f"No segments extracted from {html_path}")

    sem = asyncio.Semaphore(concurrency)
    tasks = [synthesize_text(seg.text, voice, sem) for seg in segments]
    mp3_chunks = await asyncio.gather(*tasks)

    AUDIO_DIR.mkdir(parents=True, exist_ok=True)
    pcm_path = CACHE_DIR / f"{slug}.pcm"
    mp3_path = AUDIO_DIR / f"{slug}.mp3"

    cursor_bytes = 0
    with open(pcm_path, "wb") as out:
        for seg, mp3_bytes in zip(segments, mp3_chunks):
            lead_bytes = int(SAMPLE_RATE * seg.pause_before_ms / 1000) * 2
            if lead_bytes > 0:
                out.write(b"\x00" * lead_bytes)
                cursor_bytes += lead_bytes

            pcm = trim_pcm_silence(mp3_bytes_to_pcm(mp3_bytes))
            seg.start = round(cursor_bytes / BYTES_PER_SEC, 3)
            out.write(pcm)
            cursor_bytes += len(pcm)
            seg.end = round(cursor_bytes / BYTES_PER_SEC, 3)

            trail_bytes = int(SAMPLE_RATE * seg.pause_after_ms / 1000) * 2
            if trail_bytes > 0:
                out.write(b"\x00" * trail_bytes)
                cursor_bytes += trail_bytes

    total_duration = round(cursor_bytes / BYTES_PER_SEC, 3)
    encode_pcm_to_mp3(pcm_path, mp3_path)
    pcm_path.unlink(missing_ok=True)

    return _finalize_lecture_meta(html_path, slug, title, voice, segments, total_duration, mp3_path, time.time() - t0)


def write_playlist_manifest() -> None:
    """Scan all existing audio/*.meta.js files and generate audio/playlist.js for index.html."""
    items = []
    for html_path in sorted(NOTES_DIR.glob("[0-9][0-9]_*.html")):
        slug = html_path.stem
        meta_js = AUDIO_DIR / f"{slug}.meta.js"
        mp3_path = AUDIO_DIR / f"{slug}.mp3"
        if not meta_js.exists() or not mp3_path.exists():
            continue
        raw = meta_js.read_text(encoding="utf-8")
        m = re.search(r"window\.__LECTURE_AUDIO__\s*=\s*(\{.*\});", raw, re.S)
        if not m:
            continue
        meta = json.loads(m.group(1))
        items.append(
            {
                "slug": slug,
                "href": html_path.name,
                "title": meta["title"],
                "duration": meta["duration"],
                "chapters": len(meta.get("chapters", [])),
                "sizeBytes": mp3_path.stat().st_size,
            }
        )
    AUDIO_DIR.mkdir(parents=True, exist_ok=True)
    playlist_js = AUDIO_DIR / "playlist.js"
    playlist_js.write_text(
        f"window.__LECTURE_PLAYLIST__ = {json.dumps(items, ensure_ascii=False, separators=(',', ':'))};\n",
        encoding="utf-8",
    )
    total_sec = sum(x["duration"] for x in items)
    total_mb = sum(x["sizeBytes"] for x in items) / (1024 * 1024)
    print(
        f"Playlist manifest updated: {len(items)} lectures, "
        f"{int(total_sec//3600)}h {int((total_sec%3600)//60)}m total, {total_mb:.1f} MB"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate neural audio lectures for CySec P1 HTML notes.")
    parser.add_argument("--dry-run", action="store_true", help="Print extracted segments and stats without synthesizing.")
    parser.add_argument("--sample", type=str, default="", help="In dry-run, print full script for a matching slug.")
    parser.add_argument("--only", type=str, default="", help="Only process lectures whose filename contains this string.")
    parser.add_argument("--skip-existing", action="store_true", help="Skip lectures that already have an .mp3 and .meta.js.")
    parser.add_argument("--engine", choices=["kokoro", "edge"], default="kokoro", help="TTS engine (default: kokoro).")
    parser.add_argument("--voice", type=str, default="", help="Voice name (default: am_michael for kokoro).")
    parser.add_argument("--speed", type=float, default=1.0, help="Base narration speed for kokoro (default: 1.0).")
    parser.add_argument("--workers", type=int, default=6, help="Parallel worker processes for kokoro (default: 6).")
    parser.add_argument("--model-dir", type=str, default=str(MODEL_DIR), help="Directory containing Kokoro ONNX files.")
    parser.add_argument("--concurrency", type=int, default=4, help="Concurrent requests for edge-tts (default: 4).")
    args = parser.parse_args()

    html_files = sorted(NOTES_DIR.glob("[0-9][0-9]_*.html"))
    if args.only:
        html_files = [f for f in html_files if args.only in f.name]

    if args.dry_run:
        total_segs = 0
        total_words = 0
        for f in html_files:
            segs, title = extract_and_annotate(f, write_html=False)
            words = sum(len(s.text.split()) for s in segs)
            total_segs += len(segs)
            total_words += words
            by_kind = {}
            for s in segs:
                by_kind[s.kind] = by_kind.get(s.kind, 0) + 1
            print(f"{f.name:32s} {len(segs):3d} segs  {words:5d} words  {by_kind}")
            if args.sample and args.sample in f.name:
                print("\n--- SAMPLE SCRIPT:", f.name, "---")
                for s in segs[:35]:
                    print(f"[{s.id:02d}|{s.kind:7s}] {s.text}")
                print("... (quiz tail) ...")
                for s in segs[-8:]:
                    print(f"[{s.id:02d}|{s.kind:7s}] {s.text}")
                print("--- END SAMPLE ---\n")
        print(f"TOTAL: {len(html_files)} lectures, {total_segs} segments, {total_words} spoken words (~{total_words/155:.1f} min)")
        return

    todo = []
    for f in html_files:
        slug = f.stem
        if args.skip_existing and (AUDIO_DIR / f"{slug}.mp3").exists() and (AUDIO_DIR / f"{slug}.meta.js").exists():
            print(f"[SKIP] {slug} (already exists)", flush=True)
            continue
        todo.append(f)

    if args.engine == "kokoro":
        voice = args.voice or DEFAULT_VOICE
        mdir = Path(args.model_dir)
        model_path = mdir / "kokoro-v1.0.int8.onnx"
        if not model_path.exists():
            model_path = mdir / "kokoro-v1.0.onnx"
        voices_path = mdir / "voices-v1.0.bin"
        if not model_path.exists() or not voices_path.exists():
            sys.exit(f"Kokoro model files not found in {mdir}. Expected kokoro-v1.0.int8.onnx and voices-v1.0.bin.")

        n_workers = max(1, min(args.workers, len(todo) or 1))
        cpu_count = os.cpu_count() or 8
        intra_threads = max(1, cpu_count // n_workers)
        print(
            f"Generating {len(todo)} lecture(s) with Kokoro ({voice}) using {n_workers} worker(s) x {intra_threads} threads...",
            flush=True,
        )
        t_all = time.time()
        if n_workers == 1 and todo:
            _init_kokoro_worker(str(model_path), str(voices_path), intra_threads)
            for f in todo:
                generate_lecture_kokoro(str(f), voice, args.speed)
        elif todo:
            # Schedule largest lectures first so workers finish evenly with minimal tail wait
            todo_balanced = sorted(todo, key=lambda p: p.stat().st_size, reverse=True)
            with ProcessPoolExecutor(
                max_workers=n_workers,
                initializer=_init_kokoro_worker,
                initargs=(str(model_path), str(voices_path), intra_threads),
            ) as pool:
                futs = {pool.submit(generate_lecture_kokoro, str(f), voice, args.speed): f for f in todo_balanced}
                for fut in as_completed(futs):
                    fut.result()
        write_playlist_manifest()
        print(f"All done in {time.time() - t_all:.1f}s.", flush=True)
        return

    voice = args.voice or DEFAULT_EDGE_VOICE

    async def run_edge() -> None:
        for f in todo:
            await generate_lecture(f, voice, args.concurrency)
        write_playlist_manifest()

    asyncio.run(run_edge())


if __name__ == "__main__":
    main()
