# AI Render for SketchUp

[English](README.md) | [繁體中文](README.zh-TW.md)

A SketchUp plugin that turns your 3D models into photorealistic still images and short cinematic videos using AI.

> **Author:** ftll574
> **License:** MIT

---

## What it does

This is **not a traditional renderer** (no ray tracing, path tracing, or physical light simulation). It's an *AI-assisted visualization* tool with two main features:

1. **Single-image render** — Captures the current SketchUp viewport and uses **OpenAI `gpt-image-2`** to redraw it photorealistically based on a text prompt.
2. **Cinematic orbit video** — A three-stage workflow that lets you direct the camera in SketchUp, then use AI to render that exact motion in a photorealistic style:
   - **Stage 1 — Record motion:** You orbit the camera freely in SketchUp; the plugin samples the camera state in the background.
   - **Stage 2 — Render keyframes:** Pick 1–3 timestamps; the plugin extracts those frames and runs each through `gpt-image-2` to produce photorealistic style references.
   - **Stage 3 — Generate final video:** The structure video (your camera path) and the photorealistic keyframes (your style) are fed to **ByteDance Seedance 2.0** via fal.ai, which produces a video that follows your motion exactly while looking like the AI-rendered keyframes.

A persistent **history** system stores intermediate artifacts so a failed step never wastes credits — you can resume an in-flight fal.ai job, or reuse already-rendered keyframes for a different final video.

See `docs/spec.md` for the full specification and `docs/vibe-coding-report.md` for the design journey.

---

## Screenshots

![Preview](assets/preview.png)

---

## Installation

### 1. Install the plugin

Download `dist/ai_render.rbz` from this repo.

In SketchUp:
- **Window → Extension Manager**
- Click **Install Extension** at the bottom-left
- Select the downloaded `ai_render.rbz`
- Accept the unsigned-extension warning (this plugin is not Trimble-signed)
- Restart SketchUp

After installation you will see a new **AI Render** submenu under **Extensions**, plus a toolbar with three icons.

### 2. Install ffmpeg (required for video features)

Single-image render does *not* need ffmpeg. The video workflow does.

- **macOS:** `brew install ffmpeg`
- **Windows:** download from [ffmpeg.org](https://ffmpeg.org/download.html), unzip, and either add the `bin` folder to PATH or paste the full path to `ffmpeg.exe` into the plugin Settings.
- **Linux:** `sudo apt install ffmpeg` (or your distro's equivalent)

In SketchUp, open **Extensions → AI Render → Settings** and click **Check ffmpeg** to confirm it is detected.

### 3. Get API keys

You need **two** API keys:

| Service | Used for | Where to get it |
|---|---|---|
| **OpenAI** | `gpt-image-2` (single render + keyframe rendering) | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) |
| **fal.ai** | Seedance 2.0 (final video generation) | [fal.ai/dashboard/keys](https://fal.ai/dashboard/keys) |

> **Important:** `gpt-image-2` requires your OpenAI organization to have completed [identity verification](https://help.openai.com/en/articles/10910291). Without it you will get a 403 error.

Open **Extensions → AI Render → Settings** and paste both keys. They are stored in SketchUp's per-user preferences.

---

## How to use

### A. Single-image render (the simple flow)

1. Position your SketchUp camera the way you want it.
2. **Extensions → AI Render → Single Render**
3. Pick a style preset (Modern Realistic, Golden Hour, Japanese Minimal, etc.) or write your own prompt.
4. Click **Start Render** and wait 30–90 seconds.
5. The result appears in the dialog with a "Show in Finder/Explorer" link.

**Cost:** ~$0.02 (low) / ~$0.07 (medium) / ~$0.19 (high) per image.

### B. Cinematic orbit video (the main feature)

1. Open **Extensions → AI Render → Orbit Video**.

2. **Stage 1 — Record motion**
   - Click **Start Recording**, then return to SketchUp and orbit/pan/zoom freely.
   - Aim for **8–12 seconds** of smooth motion (Seedance has a 15-second cap).
   - Click **Stop Recording**. The plugin replays your camera samples to produce a clean structure video at 24 fps, then shows a horizontal scrollable thumbnail gallery (8–16 thumbnails depending on duration).

3. **Stage 2 — Pick keyframes**
   - Single-click 1–3 thumbnails to mark them as keyframes (numbered badges show the order). Double-click any thumbnail for a full-screen lightbox preview.
   - Choose a style preset and edit the prompt.
   - Click **Render Keyframes**. Each keyframe takes 30–60 seconds. If one fails (OpenAI 5xx is common), the others continue and you see a warning.
   - Click any rendered keyframe to view it full-screen.

4. **Stage 3 — Generate final video**
   - Optionally add an extra style hint (e.g., `cinematic, dust particles in air`).
   - Pick a duration (`auto`, 5/8/10/15s) and aspect ratio.
   - Click **Generate Final Video**. fal.ai uploads, queues, and renders your video over 2–5 minutes; the dialog updates with progress.
   - The final video appears with a built-in player and a path to find it on disk.

**Cost per video** (approximate):
- 3 keyframes × medium quality ≈ **$0.21** (OpenAI)
- Seedance 2.0 fast 720p with video reference: ~$0.18/sec → 10 sec ≈ **$1.80** (fal.ai)
- **Total: ~$2 per video.**

### C. History (recovering from failures)

Open **Extensions → AI Render → History**.

Every video task is auto-saved at every stage, so you never lose progress when something fails.

- **▶ Play** — opens the final video in the built-in player.
- **↻ Resume** (orange button) — appears when fal.ai accepted a job but the result was not retrieved (network error, dialog closed, polling glitch). Pulls the result without re-submitting and **without paying again**. fal.ai keeps results for ~24 hours.
- **Load Keyframes** — reopens the video dialog with Stage 1 and Stage 2 already complete, so you can jump straight to generating a different final video. **No re-rendering of OpenAI keyframes.**
- **Load Structure** — reopens the video dialog with the structure video loaded but no keyframes, useful when you want to try a totally new style.
- **Delete** — removes the task and its files.

The history caps at **20 tasks**; older ones are automatically purged with their files.

---

## Project structure

```
sketchup-ai-render/
├── ai_render.rb               # Plugin entry point (registered with SketchupExtension)
├── ai_render/
│   ├── main.rb                # Menu, toolbar, module loading
│   ├── settings.rb            # Persistent per-user settings (API keys, prompts, ffmpeg path)
│   ├── capture.rb             # SketchUp viewport screenshot helpers
│   ├── api_client.rb          # OpenAI gpt-image-2 client (multipart upload, retry)
│   ├── recorder.rb            # Camera state sampling + replay-and-screenshot, ffmpeg muxing
│   ├── fal_client.rb          # fal.ai queue API: storage upload, submit, poll, resume
│   ├── video_pipeline.rb      # Three-stage orchestrator + history integration
│   ├── history.rb             # JSON-indexed task store with auto-cleanup
│   └── dialog.rb              # All HtmlDialog UIs (render / settings / video / history)
├── dist/
│   └── ai_render.rbz          # Pre-built installer
├── docs/
│   ├── spec.md                # Full specification
│   └── vibe-coding-report.md  # Design-journey report (human ↔ AI dialogue analysis)
├── LICENSE                    # MIT
├── .gitignore
└── README.md                  # This file
```

---

## Architecture at a glance

```
┌─────────────────────────────────────────────────────────────────┐
│                         SketchUp Ruby                           │
│                                                                 │
│   recorder.rb ──── samples camera state every 150 ms            │
│        │                                                        │
│        └──→ replay & write_image per frame ──→ ffmpeg mp4       │
│                                                                 │
│   capture.rb ──── viewport screenshot (Stage 1 single-frame)    │
│                                                                 │
│   api_client.rb ──── POST /v1/images/edits (multipart)          │
│                  ──── auto-retry on 5xx / 429 / network         │
│                                                                 │
│   fal_client.rb ──── 1) PUT to fal storage                      │
│                  ──── 2) POST to queue.fal.run/{model}          │
│                  ──── 3) poll status_url (200/202)              │
│                  ──── 4) GET response_url, download mp4         │
│                                                                 │
│   history.rb    ──── ~/<temp>/ai_render/history/                │
│                       index.json + per-task folder              │
│                                                                 │
│   dialog.rb     ──── HtmlDialog (HTML/CSS/JS) <-> Ruby callbacks│
└─────────────────────────────────────────────────────────────────┘
              │                              │
              ▼                              ▼
       OpenAI gpt-image-2              fal.ai (Seedance 2.0)
```

---

## Limitations

- **AI is not pixel-accurate.** `gpt-image-2` reinterprets your model rather than reproducing it. Window positions, decorative details, and even building shape can drift. Treat outputs as concept visualizations, not technical renderings.
- **Frame-to-frame consistency.** Each keyframe is generated independently; details (e.g., wood grain, foliage) won't match exactly between them. Seedance 2.0 smooths this in the final video, but artifacts remain.
- **Seedance hard caps.** Final video is at most 15 seconds long.
- **fal.ai retention.** Results from `request_id` are retained for ~24 hours. Resume after that window will fail.
- **macOS / Windows tested.** Linux SketchUp is not officially supported by Trimble; the plugin code is platform-aware but untested there.

---

## Troubleshooting

| Problem | Likely cause | Fix |
|---|---|---|
| `403` from OpenAI | Org not verified | Complete [verification](https://help.openai.com/en/articles/10910291) |
| `500 server_error` from OpenAI | Transient | Plugin auto-retries 2× with backoff. If it persists, OpenAI is having an outage — check [status.openai.com](https://status.openai.com) |
| `405` from fal.ai | URL path mismatch | Already handled — the plugin uses fal's returned `status_url` rather than constructing its own |
| `202` "error" from fal.ai | Misread polling response | Already handled — 202 means `IN_PROGRESS` and is treated as success |
| `ffmpeg not found` | Not installed or not in PATH | Install ffmpeg or paste full path in Settings |
| Final video won't play in dialog | SketchUp's HtmlDialog can't always play `file://` videos | Click "Show in Finder/Explorer" and open with system player |
| Lost progress mid-flow | Dialog closed / network died | Open **History**, find the task, click **Resume** or **Load Keyframes** |

---

## Development notes

This plugin was built collaboratively with Claude (Anthropic) over a single conversation. The full design journey, including the moments where human judgment overruled the AI's suggestions, is documented in `docs/vibe-coding-report.md`.

Tested with:
- SketchUp Pro 2024 / 2025 on macOS 14+ and Windows 11
- Ruby 2.7 / 3.x (whichever ships with SketchUp)
- ffmpeg 6.x

---

## License

MIT — see `LICENSE`.

This plugin uses third-party services (OpenAI, fal.ai). Their respective terms of service apply to all generated content.
