#!/usr/bin/env python3
"""扫描本地 songs/ 目录，将音频同步到 Cloudflare R2 的 audio/，同名歌词同步到 lyrics/，并自动生成 playlist.json。"""

from __future__ import annotations

import hashlib
import json
import mimetypes
import os
import re
import sys
from pathlib import Path
from urllib.parse import quote

import boto3
from botocore.exceptions import ClientError
from dotenv import load_dotenv

try:
    from mutagen import File as MutagenFile
except ImportError:
    MutagenFile = None

SUPPORTED_EXTS = {".mp3", ".m4a", ".wav", ".ogg", ".aac"}
LYRIC_EXTS = (".lrc", ".txt")
PROJECT_ROOT = Path(__file__).resolve().parent.parent
SONGS_DIR = PROJECT_ROOT / "songs"


HAS_CJK_RE = re.compile(r"[\u4e00-\u9fff]")
LEADING_NUM_RE = re.compile(r"^\s*\d+\s*[、.．\-_\s]+\s*")


def clean_song_title(raw: str) -> str:
    """去掉歌名前面的序号（如 '17、'、'06.'、'26 - '）并清理多余空白。"""
    cleaned = LEADING_NUM_RE.sub("", raw.strip()).strip()
    return cleaned or raw.strip()


def fix_gbk_mojibake(text: str) -> str:
    """修复旧 MP3 中 GBK 编码被误按 Latin-1 解码导致的乱码。"""
    if HAS_CJK_RE.search(text):
        return text
    try:
        fixed = text.encode("latin-1").decode("gb18030")
        if HAS_CJK_RE.search(fixed):
            return fixed
    except Exception:
        pass
    return text


def read_audio_meta(path: Path) -> tuple[str, str, int]:
    """智能提取歌名、演唱者与时长：中文文件名优先（避免旧 MP3 标签乱码），并自动去掉序号前缀。"""
    stem = path.stem
    title = clean_song_title(stem)
    artist = "经典红歌"
    duration = 0
    if MutagenFile is None:
        return title, artist, duration
    try:
        audio = MutagenFile(path, easy=True)
        if audio is not None:
            if getattr(audio, "info", None) and getattr(audio.info, "length", None):
                duration = int(round(audio.info.length))
            tags = getattr(audio, "tags", None)
            if tags:
                # 仅当文件名本身不含中文（如 ap1000_xxx.mp3）时，才采用 ID3 歌名标签
                if not HAS_CJK_RE.search(stem):
                    t = tags.get("title")
                    if t and str(t[0]).strip():
                        fixed_t = fix_gbk_mojibake(str(t[0]).strip())
                        title = clean_song_title(fixed_t)
                a = tags.get("artist")
                if a and str(a[0]).strip():
                    fixed_a = fix_gbk_mojibake(str(a[0]).strip())
                    if HAS_CJK_RE.search(fixed_a):
                        artist = fixed_a
    except Exception:
        pass
    return title, artist, duration


def make_song_id(filename: str) -> str:
    return hashlib.md5(filename.encode("utf-8")).hexdigest()[:12]


def find_lyric_file(audio_path: Path) -> Path | None:
    for ext in LYRIC_EXTS:
        candidate = audio_path.with_suffix(ext)
        if candidate.is_file():
            return candidate
    return None


def main() -> None:
    load_dotenv(PROJECT_ROOT / ".env")

    endpoint = os.getenv("R2_ENDPOINT", "").strip()
    access_key = os.getenv("R2_ACCESS_KEY_ID", "").strip()
    secret_key = os.getenv("R2_SECRET_ACCESS_KEY", "").strip()
    bucket = os.getenv("R2_BUCKET", "hongge-audio").strip()
    public_base = os.getenv("R2_PUBLIC_BASE_URL", "https://hongge-audio.fologde.com").strip().rstrip("/")

    if not endpoint or not access_key or not secret_key:
        print("❌ 请先在项目根目录创建 .env 文件并填好 R2_ENDPOINT / R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY")
        print("   参考模板：.env.example")
        sys.exit(1)

    if not SONGS_DIR.exists():
        SONGS_DIR.mkdir(parents=True, exist_ok=True)

    files = sorted(
        [p for p in SONGS_DIR.iterdir() if p.is_file() and p.suffix.lower() in SUPPORTED_EXTS],
        key=lambda p: p.name,
    )
    if not files:
        print(f"⚠️  未在 {SONGS_DIR} 找到音频文件（支持 {', '.join(sorted(SUPPORTED_EXTS))}）。")
        print("   请把 MP3 放进 songs/ 文件夹后再运行本脚本。")
        sys.exit(0)

    s3 = boto3.client(
        "s3",
        endpoint_url=endpoint,
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        region_name="auto",
    )

    # 获取 R2 中已存在的 audio/ 和 lyrics/ 对象，跳过同大小文件
    existing_sizes: dict[str, int] = {}
    paginator = s3.get_paginator("list_objects_v2")
    for prefix in ("audio/", "lyrics/"):
        for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
            for obj in page.get("Contents", []):
                existing_sizes[obj["Key"]] = obj["Size"]

    playlist_songs = []
    uploaded_count = 0
    skipped_count = 0
    lyrics_count = 0

    for file_path in files:
        key = f"audio/{file_path.name}"
        file_size = file_path.stat().st_size
        content_type = mimetypes.guess_type(file_path.name)[0] or "audio/mpeg"

        if existing_sizes.get(key) == file_size:
            skipped_count += 1
            print(f"⏭️  已存在，跳过: {file_path.name}")
        else:
            print(f"⬆️  正在上传: {file_path.name} ({file_size / 1024 / 1024:.2f} MB)")
            s3.upload_file(
                str(file_path),
                bucket,
                key,
                ExtraArgs={
                    "ContentType": content_type,
                    "CacheControl": "public, max-age=31536000, immutable",
                },
            )
            uploaded_count += 1

        # 检查同名 .lrc / .txt 歌词文件
        lyric_url = None
        lyric_path = find_lyric_file(file_path)
        if lyric_path is not None:
            lyric_key = f"lyrics/{lyric_path.name}"
            lyric_size = lyric_path.stat().st_size
            if existing_sizes.get(lyric_key) != lyric_size:
                print(f"📝 正在上传歌词: {lyric_path.name}")
                s3.upload_file(
                    str(lyric_path),
                    bucket,
                    lyric_key,
                    ExtraArgs={
                        "ContentType": "text/plain; charset=utf-8",
                        "CacheControl": "public, max-age=86400",
                    },
                )
            lyric_url = f"{public_base}/lyrics/{quote(lyric_path.name)}"
            lyrics_count += 1

        encoded_name = quote(file_path.name)
        title, artist, duration = read_audio_meta(file_path)
        item = {
            "id": make_song_id(file_path.name),
            "title": title,
            "artist": artist,
            "url": f"{public_base}/audio/{encoded_name}",
            "duration": duration,
        }
        if lyric_url:
            item["lyricUrl"] = lyric_url
        playlist_songs.append(item)

    playlist_payload = json.dumps(
        {"version": 1, "count": len(playlist_songs), "songs": playlist_songs},
        ensure_ascii=False,
        indent=2,
    ).encode("utf-8")

    try:
        s3.put_object(
            Bucket=bucket,
            Key="playlist.json",
            Body=playlist_payload,
            ContentType="application/json; charset=utf-8",
            CacheControl="no-cache, max-age=60",
        )
    except ClientError as exc:
        print(f"❌ 上传 playlist.json 失败: {exc}")
        sys.exit(1)

    print(
        f"\n✅ 同步完成！新上传音频 {uploaded_count} 首，跳过 {skipped_count} 首，"
        f"匹配歌词 {lyrics_count} 首，歌单共 {len(playlist_songs)} 首。"
    )
    print(f"🎵 歌单地址: {public_base}/playlist.json")


if __name__ == "__main__":
    main()
