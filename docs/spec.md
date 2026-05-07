# Specification — AI Render for SketchUp

[English](spec.md) | [繁體中文](spec.zh-TW.md)

> **Author:** ftll574
> **Status:** Implemented (v0.1)
> **Last updated:** 2026-05-07

## 1. Background

Traditional SketchUp rendering plugins (V-Ray, Enscape, Twilight, Thea) are mature but cost hundreds of dollars and require deep configuration knowledge: PBR materials, light setup, sun positioning, denoising parameters, and so on. They are powerful but slow to learn and slow to iterate.

In late 2025 / early 2026, multimodal AI models (`gpt-image-2`, Seedance 2.0, Veo 3.1, Kling 3.0) have reached a quality level where a *non-physically-accurate* but *visually convincing* render can be produced from a 3D viewport screenshot in under a minute, with no PBR setup at all.

This project explores whether a thin SketchUp-native plugin around these AI services can deliver useful concept visualizations to people who aren't rendering experts — primarily architects, designers, and students producing client-facing imagery early in a project.

## 2. Goals

- **G1.** Render the current SketchUp viewport into a photorealistic still image with one click + one prompt.
- **G2.** Produce a short cinematic video that follows a user-directed camera path while looking photorealistic.
- **G3.** Never make the user pay twice for the same artifact: every billable AI output is persisted and resumable.
- **G4.** Ship as a single `.rbz` file that installs through SketchUp's standard Extension Manager.
- **G5.** Work entirely from within SketchUp; no external desktop apps to install (except `ffmpeg`).

## 3. Non-Goals

- **NG1.** *Not* a physically-based renderer. No ray tracing, no light simulation, no material accuracy.
- **NG2.** *Not* a material-back-application tool. The AI render does not modify the SketchUp model's materials. (Considered and explicitly rejected — see report §3.)
- **NG3.** *Not* a long-form video tool. The AI video is capped at 15 seconds (Seedance limit).
- **NG4.** *Not* an offline tool. Every render requires network and external API credits.
- **NG5.** *Not* a real-time renderer. Each output takes 30 seconds to several minutes.

## 4. User stories

| # | As a … | I want to … | So that … |
|---|---|---|---|
| U1 | architect | render my current SketchUp view photorealistically with one prompt | I can show a client what a space might feel like without setting up V-Ray |
| U2 | designer | record an orbit around my building inside SketchUp and have AI render that motion | I can ship a short walkaround clip for a proposal in 5 minutes |
| U3 | hobbyist | switch styles (golden hour / rainy / Japanese minimal) on the same view in seconds | I can compare moods without re-rendering |
| U4 | any user | recover from a failed video generation without paying again | a transient API error doesn't cost me $2 |
| U5 | any user | reuse already-rendered keyframes with a different final prompt | I can iterate on the final video without paying for keyframe re-rendering |

## 5. Functional requirements

### 5.1 Single-image render (FR-A)

- **FR-A1.** A menu item and toolbar button labelled **Single Render**.
- **FR-A2.** A modal dialog with: style preset dropdown (≥6 presets), prompt textarea pre-filled from the preset, **Start Render** button.
- **FR-A3.** On Start: capture the current viewport at 1536×1024 PNG, upload to OpenAI `gpt-image-2` via the `/v1/images/edits` endpoint with the prompt and chosen quality/size.
- **FR-A4.** Display the result inline in the dialog with a **Show in Finder/Explorer** link.
- **FR-A5.** Persist last-used prompt and selected preset across sessions.
- **FR-A6.** Auto-retry up to 2× with exponential backoff on HTTP 429 / 500 / 502 / 503 / 504 / network errors.

### 5.2 Cinematic orbit video (FR-B)

#### Stage 1 — Recording (FR-B1)

- **FR-B1.1.** A **Start Recording** button. While active, sample the active camera (eye, target, up, perspective, fov, aspect) every 150 ms.
- **FR-B1.2.** Show a live elapsed-time counter and sample count.
- **FR-B1.3.** A **Stop Recording** button.
- **FR-B1.4.** On stop: replay the camera samples while screenshotting one frame per output frame (24 fps), then mux to `mp4` via ffmpeg (`libx264`, `yuv420p`, CRF 20).
- **FR-B1.5.** Generate a horizontal scrollable thumbnail gallery of 8–16 thumbnails (1.5 per second of duration, clamped). Thumbnails appear progressively as ffmpeg extracts each one.
- **FR-B1.6.** Each thumbnail: single-click to select as keyframe, double-click for full-screen lightbox preview.

#### Stage 2 — Keyframe rendering (FR-B2)

- **FR-B2.1.** User selects 1–3 thumbnails. Selected thumbnails display a numbered badge indicating selection order.
- **FR-B2.2.** A style preset and prompt control identical to FR-A2.
- **FR-B2.3.** **Render Keyframes** button. For each selected timestamp: extract that frame from the structure video via ffmpeg, then send it through `gpt-image-2` with the prompt.
- **FR-B2.4.** Per-keyframe partial-failure tolerance: if rendering of a single keyframe fails after retries, log the failure but continue with the rest. Stage 3 may proceed with at least 1 successful keyframe.
- **FR-B2.5.** Display rendered keyframes in a 3-column grid; clicking any opens a full-screen lightbox.

#### Stage 3 — Final video (FR-B3)

- **FR-B3.1.** Optional extra prompt textarea, duration dropdown (`auto` / 5 / 8 / 10 / 15s), aspect ratio dropdown.
- **FR-B3.2.** **Generate Final Video** button. Workflow:
   1. Upload structure video and all keyframes to fal.ai storage.
   2. POST to `queue.fal.run/bytedance/seedance-2.0/fast/reference-to-video` with `image_urls`, `video_urls`, `prompt`, `resolution`, `duration`, `aspect_ratio`.
   3. Poll the returned `status_url` until status is `COMPLETED`.
   4. Download the resulting mp4.
- **FR-B3.3.** Generated prompt template auto-references uploaded media:
  > "Render the camera motion from `@Video1` in the photorealistic visual style of `@Image1, @Image2, @Image3`. Preserve the exact camera path and timing of `@Video1`. Do not change the geometry, layout, or composition. [Additional style guidance: ...]"
- **FR-B3.4.** Inline `<video>` player for the result, with **Show in Finder/Explorer** fallback.

### 5.3 History (FR-C)

- **FR-C1.** A `history/index.json` index in the plugin's data directory, plus one folder per task containing the persisted artifacts: `structure.mp4`, `keyframe_N.png`, `final.mp4`.
- **FR-C2.** A new task is created at the start of Stage 1 (video flow). Each subsequent stage updates the same task record with new artifacts and a `stage` field (`recording` → `structure_done` → `keyframes_partial` → `keyframes_done` → `submitting` → `fal_in_progress` → `completed` / `failed`).
- **FR-C3.** When fal.ai returns a `request_id` after submission, **persist that ID immediately** (before polling begins). This is critical for resume-after-failure.
- **FR-C4.** A **History** dialog lists all tasks newest-first. Each task shows: thumbnail, stage badge, prompt, error (if any), metadata (duration, resolution, fal id), keyframe strip.
- **FR-C5.** Per-task actions:
   - **Play** — opens final video in lightbox player.
   - **Resume** — re-polls fal.ai with stored `request_id` and downloads the result without re-submitting (no second charge). Available only when `fal_request_id` is set and `final_video` is missing.
   - **Load Keyframes** — opens the video dialog with stages 1 & 2 marked complete; user can jump to Stage 3 with different parameters.
   - **Load Structure** — opens the video dialog with Stage 1 complete only; user can re-pick keyframes.
   - **Delete** — removes record and files.
- **FR-C6.** Hard cap of 20 tasks; older ones (and their files) are automatically purged when new tasks are created.
- **FR-C7.** History dialog shows total disk usage of the history directory.

### 5.4 Settings (FR-D)

- **FR-D1.** Persistent storage of: OpenAI API key, OpenAI quality, OpenAI image size, fal.ai API key, fal.ai resolution, ffmpeg path. Storage uses SketchUp's `read_default` / `write_default` (per-user prefs).
- **FR-D2.** API key fields are `<input type="password">`.
- **FR-D3.** A **Check ffmpeg** button that resolves and reports the executable path.

## 6. Non-functional requirements

| # | Requirement |
|---|---|
| NFR-1 | Installation: a single `.rbz` archive with the entry script at the root and the module folder alongside it. |
| NFR-2 | Cross-platform: macOS (path handling, `open -R`) and Windows (`explorer.exe /select`). |
| NFR-3 | No bundled binaries beyond what SketchUp ships with Ruby. ffmpeg is the user's responsibility. |
| NFR-4 | All HTTP done via stdlib `Net::HTTP` (no native gems required, since SketchUp Ruby bundling is restrictive). |
| NFR-5 | Multipart form encoding implemented manually for the OpenAI upload (no `multipart-post` gem). |
| NFR-6 | UI dialogs use `UI::HtmlDialog` (Chromium-based, supports modern HTML/CSS/JS). |
| NFR-7 | Long operations must not block the SketchUp UI thread — use `UI.start_timer` to interleave callback updates with HTTP work. |
| NFR-8 | Error messages must be actionable. 401 should say "check API key", 403 should mention the OpenAI verification requirement, 405 should report the URL it tried, etc. |
| NFR-9 | API keys are never logged or transmitted anywhere except their respective providers. |

## 7. Architecture

### 7.1 Module layout

```
ai_render.rb                  Entry point (registers SketchupExtension)
ai_render/
├── main.rb                   Menu / toolbar registration; module loader
├── settings.rb               Settings + style presets + accessors
├── capture.rb                SketchUp viewport screenshots
├── api_client.rb             OpenAI gpt-image-2 client
├── recorder.rb               Camera state sampling, replay-screenshot, ffmpeg
├── fal_client.rb             fal.ai queue API client (upload + submit + poll + resume)
├── video_pipeline.rb         Three-stage orchestrator with history integration
├── history.rb                JSON-indexed task store
└── dialog.rb                 All HtmlDialog UIs (render / settings / video / history)
```

### 7.2 Data flow — single render

```
User clicks "Start Render"
  → capture.rb captures /tmp/ai_render_capture_*.png (1536×1024)
  → api_client.rb POSTs multipart to /v1/images/edits
    → on 5xx/429/network: wait & retry up to 2×
  → response is base64-decoded and saved to /tmp/ai_render_result_*.png
  → dialog.rb embeds it as data: URL for inline preview
```

### 7.3 Data flow — orbit video

```
[Stage 1]
User starts recording
  → recorder.rb samples (eye, target, up, fov, ...) every 150 ms into an array
User stops recording
  → recorder.rb interpolates per output-frame, screenshots each → ffmpeg mp4
  → video_pipeline.rb calls history.rb to create task, copies mp4 into history dir
  → dialog.rb extracts gallery thumbnails progressively

[Stage 2]
User selects timestamps + clicks Render Keyframes
  for each timestamp:
    → ffmpeg extracts that frame from the structure mp4
    → api_client.rb runs the frame through gpt-image-2 with prompt
    → on success: history.rb stores the rendered png; pipeline updates task.keyframes
    → on per-frame failure: log failure, continue with next

[Stage 3]
User clicks Generate Final Video
  → fal_client.rb uploads each png + the structure mp4 to fal storage (PUT returns public URL)
  → fal_client.rb POSTs to queue.fal.run/{model} with the public URLs and prompt
  → on submit_response: pipeline.rb writes fal_request_id to history immediately
  → fal_client.rb polls submit_response.status_url every 2-5 sec
    HTTP 200 with status=COMPLETED: GET response_url to retrieve video URL
    HTTP 202 with status=IN_PROGRESS / IN_QUEUE: continue polling
    other codes: throw structured error
  → download mp4 to /tmp/, copy into history dir
  → pipeline.rb sets task.stage = completed, final_video = path
```

### 7.4 Resume flow

```
User clicks Resume on a History row
  → video_pipeline.rb calls fal_client.resume_job(request_id, status_url, response_url)
  → fal_client.rb skips upload + submit, goes straight to polling existing request_id
  → on COMPLETED: download, store in history, update task
  → on >24h stale: fal returns 404; user is told to re-run
```

## 8. Technology choices and rationale

| Choice | Why this, why not alternatives |
|---|---|
| **Ruby plugin (not C++ Extension SDK)** | SketchUp's Ruby API is lower-friction for shipping a UI-heavy tool. C++ would only matter if we were doing heavy in-process compute, which we are not (all rendering is offloaded to APIs). |
| **OpenAI `gpt-image-2`** for stills + keyframes | Best image-edit (image-to-image with prompt) quality available at the time of build. Alternatives considered: Stable Diffusion (requires self-hosted GPU, no managed API at quality parity), Imagen 4 (image edit not yet in public API), Flux (no image-edit endpoint with this fidelity). |
| **fal.ai** for video generation | Only major aggregator that exposes Seedance 2.0's `reference-to-video` endpoint (image + video reference combined). OpenRouter was evaluated but currently lacks `reference_videos` input — see report §4. |
| **Seedance 2.0 `fast/reference-to-video`** | Uniquely supports a *reference video* input that constrains motion. This is what makes "your camera path, AI's appearance" possible. Veo 3.1, Kling 3.0, and Sora 2 only do text-to-video and image-to-video, not video-to-video with separate style references. |
| **Sample-then-replay recording** (instead of live-screenshot) | `view.write_image` takes 100–300 ms per call — too slow for live recording at 24 fps. Sampling camera state into RAM at 150 ms is fast, then we screenshot during a separate replay pass. Trade-off: the output isn't pixel-identical to what the user saw live, but motion is smooth. |
| **History as JSON + filesystem** (not SQLite) | No native gem available in SketchUp Ruby without complicated bundling. JSON + per-task folders is good enough for a 20-row cap. |
| **Manual multipart encoding** for OpenAI uploads | Same — `multipart-post` is not bundled. ~30 lines of Ruby covers our use case. |
| **`UI::HtmlDialog`** for UI | Built-in Chromium-based panel. Fully supports modern HTML/CSS/JS, animations, lightboxes, async patterns. Older `UI::WebDialog` is deprecated and inconsistent across platforms. |

## 9. Limits and known issues

- **AI fidelity drift.** `gpt-image-2` does not reproduce SketchUp geometry exactly. Window placements, secondary masses, and decorations can shift. This is fundamental to the approach and not fixable without a different model class.
- **Keyframe-to-keyframe inconsistency.** Each keyframe is generated independently. Wood grain, foliage, and reflective surfaces will differ. Seedance 2.0 hides most of this in the final video, but it can still flicker.
- **Seedance 15-second cap.** Longer videos require chained generations, which is out of scope.
- **fal.ai 24-hour result retention.** After 24 h, `request_id` returns 404 and resume fails.
- **gpt-image-2 verification gate.** Some users will hit 403 until they verify their OpenAI org.
- **No SketchUp Mac retina scaling adjustments.** Screenshots use the SketchUp-reported viewport pixel ratio, which is correct on most setups but has not been tested on every macOS retina configuration.

## 10. Out of scope (for v0.1) but considered

| Feature | Status | Reason |
|---|---|---|
| AI render → SketchUp material reapplication | Rejected | Requires intrinsic image decomposition, far beyond a one-day build. See report §3. |
| OpenRouter as a unified provider | Rejected | OpenRouter video API does not yet support reference-video input, which would force a downgrade to image-to-video and lose the camera-path-control core idea. See report §4. |
| Recording via SketchUp Scenes/Pages | Rejected | The "guided record" mode we shipped was the user's preference. SketchUp Scenes would have been more deterministic but less expressive. |
| Code signing for SketchUp Extension Warehouse | Out of scope | Requires submission to Trimble. Acceptable for v0.1 to ship as unsigned. |
| Localization | Out of scope | English UI only. |
| Cost dashboard | Out of scope | User checks their own provider dashboards. |

## 11. Future work

- **Multiple-take recording.** Record several short orbits, choose the best one, drop the rest.
- **Seedance 2.0 standard tier** (1080p) as a Settings option.
- **Veo 3.1 / Kling 3.0** as alternative providers, each behind a Settings selector.
- **Cost tracking.** Sum API costs per task in the History view.
- **Local screenshot batching** for higher-FPS structure videos.
- **Better error recovery for keyframe rendering.** Retry only the failed timestamps without re-running the successful ones.
