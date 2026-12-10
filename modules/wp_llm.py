"""wp's brain: an LLM tags every wallpaper once (cached), then picks the set for a vibe.

    wp-llm index [--limit N]     tag wallpapers that are not in the index yet (resumable)
    wp-llm pick "<vibe>"         choose the wallpapers that fit the vibe; writes the rotation set
    wp-llm status                index coverage and the current vibe

Paths come from the environment the `wp` shell wrapper sets: WP_WALL_DIR, WP_STATE_DIR.
The Gemini key is GEMINI_API_KEY, or ~/.config/wp/env (KEY=value lines), or the
sops-nix user secret `google_api_key`.
"""

from __future__ import annotations

import argparse
import base64
import io
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import httpx
from PIL import Image
from pydantic import BaseModel, Field, ValidationError, field_validator

MODEL = os.environ.get("WP_MODEL", "gemini-3.8-flash")
GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent"
IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg"}
THUMB_SIDE = 384
BATCH = 12
WORKERS = 2
RETRIES = 6

TAG_PROMPT = (
    "You are tagging desktop wallpapers for a search index. For EACH image, in order, return "
    "one object: subject (what it shows, under 8 words), tags (5 to 10 lowercase words: content, "
    "setting, time of day, weather, objects, genre), mood (1 to 3 words), colors (dominant "
    "palette, 1 to 3 words), style (one of: photo, digital art, anime, pixel art, minimal, "
    "abstract, 3d render, painting). Reply with a JSON array with exactly {n} objects, "
    "index i from 0 to {last}."
)

PICK_PROMPT = (
    "A user wants desktop wallpapers matching the vibe: \"{vibe}\".\n"
    "Below is an index of wallpapers, one per line: id, subject, tags, mood, colors, style.\n"
    "Select every wallpaper that genuinely fits the vibe, best matches first. Interpret the vibe "
    "the way a person would (content, mood, palette, style all count). Be inclusive enough to "
    "give variety, but do not pad with images that do not fit; if fewer than 8 fit, return "
    "fewer. Reply with JSON: {{\"ids\": [int, ...], \"label\": \"2-4 word name for this set\"}}.\n\n"
    "{listing}"
)


def _words(value: object) -> str:
    """The model sometimes answers a list where a phrase was asked for; accept both."""
    return " ".join(str(v) for v in value) if isinstance(value, list) else str(value)


def _word_list(value: object) -> list[str]:
    return [str(v) for v in value] if isinstance(value, list) else str(value).replace(",", " ").split()


class Entry(BaseModel):
    subject: str
    tags: list[str] = Field(min_length=1, max_length=12)
    mood: str = ""
    colors: list[str] = Field(default_factory=list, max_length=6)
    style: str = ""

    @field_validator("subject", "mood", "style", mode="before")
    @classmethod
    def _phrase(cls, v: object) -> str:
        return _words(v)

    @field_validator("tags", "colors", mode="before")
    @classmethod
    def _list(cls, v: object) -> list[str]:
        return _word_list(v)[:12]

    @property
    def line(self) -> str:
        return f"{self.subject} | {' '.join(self.tags)} | {self.mood} | {' '.join(self.colors)} | {self.style}"


class Tagged(Entry):
    i: int = -1  # the model is asked for it but often omits it; order is what we rely on


class Pick(BaseModel):
    ids: list[int]
    label: str = ""


class Paths(BaseModel):
    wall_dir: Path
    state_dir: Path

    @classmethod
    def from_env(cls) -> Paths:
        return cls(
            wall_dir=Path(os.environ.get("WP_WALL_DIR", Path.home() / ".local/share/wallpapers")),
            state_dir=Path(
                os.environ.get(
                    "WP_STATE_DIR",
                    Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
                    / "wallpaper-rotation",
                )
            ),
        )

    @property
    def index_file(self) -> Path:
        return self.state_dir / "index.json"

    @property
    def vibe_file(self) -> Path:
        return self.state_dir / "vibe"

    @property
    def vibe_set_file(self) -> Path:
        return self.state_dir / "vibe.files"

    def wallpapers(self) -> list[Path]:
        """Every image under the wallpaper dir; collections are symlinks, so follow them."""
        if not self.wall_dir.exists():
            return []
        found = [
            Path(root) / name
            for root, _dirs, files in os.walk(self.wall_dir, followlinks=True)
            for name in files
            if Path(name).suffix.lower() in IMAGE_SUFFIXES
        ]
        return sorted(p for p in found if p.is_file())

    def rel(self, p: Path) -> str:
        return str(p.relative_to(self.wall_dir))


class Index(BaseModel):
    entries: dict[str, Entry] = Field(default_factory=dict)

    @classmethod
    def load(cls, path: Path) -> Index:
        if not path.exists():
            return cls()
        return cls.model_validate_json(path.read_text())

    def save(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".json.tmp")
        tmp.write_text(self.model_dump_json())
        tmp.replace(path)


# ---------------------------------------------------------------------------
# Gemini
# ---------------------------------------------------------------------------


def api_key() -> str:
    if key := os.environ.get("GEMINI_API_KEY"):
        return key
    env_file = Path.home() / ".config/wp/env"
    if env_file.exists():
        for line in env_file.read_text().splitlines():
            name, sep, value = line.strip().partition("=")
            if sep and name == "GEMINI_API_KEY":
                return value.strip().strip("'\"")
    sops = Path.home() / ".config/sops-nix/secrets/google_api_key"
    if sops.exists():
        return sops.read_text().strip()
    sys.exit("wp: no Gemini key: set GEMINI_API_KEY or put GEMINI_API_KEY=... in ~/.config/wp/env")


def generate(parts: list[dict], key: str, max_tokens: int) -> str:
    payload = {
        "contents": [{"parts": parts}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "temperature": 0.2,
            "maxOutputTokens": max_tokens,
        },
    }
    delay = 5.0
    for attempt in range(RETRIES):
        r = httpx.post(GEMINI_URL, json=payload, headers={"x-goog-api-key": key}, timeout=120)
        if r.status_code in (429, 500, 502, 503):
            retry_after = float(r.headers.get("retry-after", delay))
            time.sleep(min(retry_after, 90))
            delay = min(delay * 2, 90)
            continue
        r.raise_for_status()
        return r.json()["candidates"][0]["content"]["parts"][0]["text"]
    sys.exit(f"wp: Gemini kept refusing after {RETRIES} tries (rate limit?)")


# ---------------------------------------------------------------------------
# index
# ---------------------------------------------------------------------------


UNREADABLE = Tagged(subject="unreadable file", tags=["unreadable"], style="unreadable")


def thumbnail(path: Path) -> dict | None:
    """A small JPEG for the model, or None when the file is not a readable image."""
    try:
        with Image.open(path) as im:
            im = im.convert("RGB")
            im.thumbnail((THUMB_SIDE, THUMB_SIDE))
            buf = io.BytesIO()
            im.save(buf, format="JPEG", quality=70)
    except (OSError, ValueError, Image.DecompressionBombError):
        return None
    return {"inline_data": {"mime_type": "image/jpeg", "data": base64.b64encode(buf.getvalue()).decode()}}


def tag_batch(paths: list[Path], key: str) -> list[Tagged]:
    """Tags aligned with `paths`; files Pillow cannot open are recorded as unreadable so they are
    neither retried nor ever picked."""
    thumbs = [(p, thumbnail(p)) for p in paths]
    readable = [t for _, t in thumbs if t]
    tagged: list[Tagged] = []
    if readable:
        parts: list[dict] = []
        for i, t in enumerate(readable):
            parts.append({"text": f"image {i}:"})
            parts.append(t)
        parts.append({"text": TAG_PROMPT.format(n=len(readable), last=len(readable) - 1)})
        raw = json.loads(generate(parts, key, max_tokens=4096))
        tagged = [Tagged.model_validate(o) for o in raw]
        if len(tagged) != len(readable):
            raise ValueError(f"expected {len(readable)} entries, got {len(tagged)}")
    it = iter(tagged)
    return [next(it) if t else UNREADABLE for _, t in thumbs]


def cmd_index(paths: Paths, limit: int | None) -> None:
    key = api_key()
    index = Index.load(paths.index_file)
    todo = [p for p in paths.wallpapers() if paths.rel(p) not in index.entries]
    if limit:
        todo = todo[:limit]
    if not todo:
        print(f"index complete: {len(index.entries)} wallpapers")
        return
    print(f"tagging {len(todo)} wallpapers ({len(index.entries)} already indexed)")
    batches = [todo[i : i + BATCH] for i in range(0, len(todo), BATCH)]
    done = 0

    def work(batch: list[Path]) -> tuple[list[Path], list[Tagged] | Exception]:
        try:
            return batch, tag_batch(batch, key)
        except (httpx.HTTPError, ValueError, ValidationError, json.JSONDecodeError, KeyError) as e:
            return batch, e

    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        for batch, result in pool.map(work, batches):
            if isinstance(result, Exception):
                print(f"  batch failed ({type(result).__name__}: {str(result)[:80]}); will retry next run")
                continue
            for p, t in zip(batch, result, strict=True):
                index.entries[paths.rel(p)] = Entry(**t.model_dump(exclude={"i"}))
            done += len(batch)
            index.save(paths.index_file)
            print(f"  {len(index.entries)} indexed (+{done})")
    print(f"done: {len(index.entries)} of {len(paths.wallpapers())} wallpapers indexed")


# ---------------------------------------------------------------------------
# pick
# ---------------------------------------------------------------------------


def cmd_pick(paths: Paths, vibe: str) -> None:
    key = api_key()
    index = Index.load(paths.index_file)
    if not index.entries:
        sys.exit("wp: nothing is indexed yet; run `wp index` first")
    rels = sorted(r for r, e in index.entries.items() if e.style != "unreadable")
    listing = "\n".join(f"{i}\t{index.entries[r].line}" for i, r in enumerate(rels))
    text = generate([{"text": PICK_PROMPT.format(vibe=vibe, listing=listing)}], key, max_tokens=8192)
    pick = Pick.model_validate_json(text)
    chosen = [paths.wall_dir / rels[i] for i in pick.ids if 0 <= i < len(rels)]
    chosen = [p for p in chosen if p.exists()]
    if not chosen:
        sys.exit(f"wp: no wallpapers match '{vibe}'")
    paths.state_dir.mkdir(parents=True, exist_ok=True)
    paths.vibe_file.write_text(vibe + "\n")
    paths.vibe_set_file.write_text("\n".join(str(p) for p in chosen) + "\n")
    total = len(paths.wallpapers())
    coverage = "" if len(index.entries) >= total else f" (index covers {len(index.entries)}/{total}; run `wp index`)"
    print(f"vibe '{vibe}': {len(chosen)} wallpapers{' — ' + pick.label if pick.label else ''}{coverage}")


def cmd_status(paths: Paths) -> None:
    index = Index.load(paths.index_file)
    total = len(paths.wallpapers())
    print(f"indexed: {len(index.entries)}/{total}")
    vibe = paths.vibe_file.read_text().strip() if paths.vibe_file.exists() else ""
    n = len(paths.vibe_set_file.read_text().split()) if paths.vibe_set_file.exists() else 0
    print(f"vibe: {vibe or 'off (everything)'}" + (f" ({n} wallpapers)" if vibe else ""))


def main() -> None:
    ap = argparse.ArgumentParser(prog="wp-llm")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("index")
    s.add_argument("--limit", type=int, default=None)
    s = sub.add_parser("pick")
    s.add_argument("vibe")
    sub.add_parser("status")
    args = ap.parse_args()
    paths = Paths.from_env()
    if args.cmd == "index":
        cmd_index(paths, args.limit)
    elif args.cmd == "pick":
        cmd_pick(paths, args.vibe)
    else:
        cmd_status(paths)


if __name__ == "__main__":
    main()
