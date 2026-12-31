# 红歌匣子 (hongge-box)

因为我奶奶想听那个年代的经典红歌，市面上的音乐软件广告多、入口深、还动不动需要会员，老人用起来很不方便，所以决定自己动手建一个专属的极简红歌播放器。

## 界面预览

<p align="center">
  <img src="docs/preview.png" alt="红歌匣子界面预览" width="360" />
</p>

## 项目特性

- **一屏适老化设计**：暖米白底色 + 怀旧暗红主题，超大字体、超大按钮、零广告、防误触。
- **三端通用（Flutter）**：一套代码支持编译 **Android APK**、**iOS** 和 **H5 网页端**。
- **低成本自建托管**：音频与歌单托管在 Cloudflare R2（`https://hongge-audio.fologde.com`），自动缓存歌单、记住上次播放曲目。
- **实用功能**：支持单曲/列表循环、30/60 分钟定时关闭、长按顶部标题弹出家属维护入口（手动同步歌单）。
- **云端自动打包**：通过 GitHub Actions 自动构建 H5 和 Android APK，无需本地安装 Android Studio。

## 目录结构

```text
hongge-box/
├── app/                     # Flutter 客户端（Android / iOS / Web）
├── songs/                   # 本地存放 MP3 的目录（不提交到 Git）
├── tools/sync_r2.py         # 一键上传 songs/ 到 Cloudflare R2 并生成 playlist.json
└── .github/workflows/       # GitHub Actions 自动构建 H5 与 Android APK
```

## 快速上传歌曲到 R2

1. 复制 `.env.example` 为 `.env`，填入你的 Cloudflare R2 API Token 信息。
2. 安装脚本依赖：
   ```bash
   pip3 install -r tools/requirements.txt
   ```
3. 把 `.mp3` 文件放进 `songs/` 目录，运行同步脚本：
   ```bash
   python3 tools/sync_r2.py
   ```
4. 脚本会自动将新歌上传至 R2 的 `audio/` 目录，并更新 `https://hongge-audio.fologde.com/playlist.json`。
