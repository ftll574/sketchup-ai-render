# AI Render for SketchUp

[English](README.md) | [繁體中文](README.zh-TW.md)

一款 SketchUp 外掛，使用 AI 將你的 3D 模型轉成擬真靜態圖與短篇電影級影片。

> **作者：** ftll574
> **授權：** MIT

---

## 它能做什麼

這**不是傳統渲染器**（沒有光線追蹤、路徑追蹤或物理光照模擬），而是一套 **AI 輔助視覺化** 工具，主要有兩個功能：

1. **單張圖渲染** — 擷取目前 SketchUp 視口，並依文字提示詞用 **OpenAI `gpt-image-2`** 重畫成擬真風格。
2. **電影級環繞影片** — 一套三階段工作流，讓你在 SketchUp 中親自指導鏡頭，然後讓 AI 用擬真風格渲染這段運鏡：
   - **階段 1 — 錄製運鏡：** 你在 SketchUp 中自由環繞鏡頭，外掛在背景採樣鏡頭狀態。
   - **階段 2 — 渲染關鍵影格：** 挑 1–3 個時間點，外掛擷取那些影格並各自送入 `gpt-image-2`，產出擬真風格參考。
   - **階段 3 — 生成最終影片：** 結構影片（你的鏡頭路徑）和擬真關鍵影格（你的風格）一起餵給 fal.ai 的 **ByteDance Seedance 2.0**，產出一支動作完全跟隨你的運鏡、外觀貼近 AI 渲染關鍵影格的影片。

持久化的**歷史紀錄**系統儲存每個中間產物，所以失敗的步驟絕不浪費 credit — 你可以續跑 fal.ai 的進行中工作，或重複利用已渲染好的關鍵影格產出不同的最終影片。

完整規格見 `docs/spec.zh-TW.md`，設計過程見 `docs/vibe-coding-report.zh-TW.md`。

---

## 截圖

![Preview](assets/preview.png)

---

## 安裝

### 1. 安裝外掛

從本 repo 下載 `dist/ai_render.rbz`。

在 SketchUp 中：
- **Window → Extension Manager**
- 點左下角的 **Install Extension**
- 選擇剛下載的 `ai_render.rbz`
- 接受未簽章外掛的警告（本外掛未經 Trimble 簽章）
- 重啟 SketchUp

安裝後會在 **Extensions** 下看到新的 **AI Render** 子選單，並多出一條三個按鈕的工具列。

### 2. 安裝 ffmpeg（影片功能必備）

單張圖渲染**不需要** ffmpeg，影片工作流需要。

- **macOS：** `brew install ffmpeg`
- **Windows：** 從 [ffmpeg.org](https://ffmpeg.org/download.html) 下載、解壓，把 `bin` 資料夾加入 PATH，或在外掛 Settings 中貼上 `ffmpeg.exe` 完整路徑。
- **Linux：** `sudo apt install ffmpeg`（或對應發行版的等價指令）

在 SketchUp 中開 **Extensions → AI Render → Settings**，按 **Check ffmpeg** 確認被偵測到。

### 3. 取得 API key

你需要**兩把** API key：

| 服務 | 用途 | 申請位置 |
|---|---|---|
| **OpenAI** | `gpt-image-2`（單張渲染 + 關鍵影格渲染） | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) |
| **fal.ai** | Seedance 2.0（最終影片生成） | [fal.ai/dashboard/keys](https://fal.ai/dashboard/keys) |

> **重要：** `gpt-image-2` 要求你的 OpenAI 組織完成 [identity verification](https://help.openai.com/en/articles/10910291)，否則會吃到 403 錯誤。

開 **Extensions → AI Render → Settings** 並貼上兩把 key，會存在 SketchUp 的個人偏好設定中。

---

## 使用方式

### A. 單張圖渲染（簡單流程）

1. 把 SketchUp 鏡頭擺到你想要的位置。
2. **Extensions → AI Render → Single Render**
3. 選一個風格 preset（Modern Realistic、Golden Hour、Japanese Minimal 等），或自寫提示詞。
4. 按 **Start Render**，等 30–90 秒。
5. 結果直接在對話框中顯示，並附「Show in Finder/Explorer」連結。

**費用：** 每張圖約 $0.02（low）/ $0.07（medium）/ $0.19（high）。

### B. 電影級環繞影片（主功能）

1. 開 **Extensions → AI Render → Orbit Video**。

2. **階段 1 — 錄製運鏡**
   - 按 **Start Recording**，回到 SketchUp 自由 orbit/pan/zoom。
   - 目標 **8–12 秒**流暢運鏡（Seedance 上限 15 秒）。
   - 按 **Stop Recording**。外掛會重播鏡頭採樣，產出 24 fps 的乾淨結構影片，接著顯示一條可水平滾動的縮圖列（依時長 8–16 張）。

3. **階段 2 — 挑選關鍵影格**
   - 單擊 1–3 張縮圖標記為關鍵影格（編號徽章顯示順序）。雙擊任一張可開啟全螢幕燈箱預覽。
   - 選一個風格 preset 並編輯提示詞。
   - 按 **Render Keyframes**。每張關鍵影格 30–60 秒。若有一張失敗（OpenAI 5xx 常見），其他會繼續，並顯示警告。
   - 點任一張已渲染好的關鍵影格可全螢幕預覽。

4. **階段 3 — 生成最終影片**
   - 視需要再加一段風格提示（例如 `cinematic, dust particles in air`）。
   - 選時長（`auto`、5 / 8 / 10 / 15 秒）和長寬比。
   - 按 **Generate Final Video**。fal.ai 上傳、排隊、渲染你的影片約 2–5 分鐘；對話框會即時更新進度。
   - 最終影片附內建播放器，並提供檔案路徑。

**每支影片費用**（概略）：
- 3 張關鍵影格 × medium 品質 ≈ **$0.21**（OpenAI）
- Seedance 2.0 fast 720p 配參考影片：約 $0.18/秒 → 10 秒 ≈ **$1.80**（fal.ai）
- **總計：約每支 $2。**

### C. 歷史紀錄（從失敗中恢復）

開 **Extensions → AI Render → History**。

每個影片任務在每個階段都會自動存檔，所以失敗時絕不會丟進度。

- **▶ Play** — 在內建播放器開啟最終影片。
- **↻ Resume**（橘色按鈕）— 當 fal.ai 已接受工作但結果未取得時出現（網路錯誤、對話框關閉、輪詢出包）。直接拉結果、不重送、**不再扣費**。fal.ai 會保留結果約 24 小時。
- **Load Keyframes** — 重新開啟影片對話框，階段 1 與階段 2 已標記完成，可直接跳到生成不同的最終影片。**不會重渲染 OpenAI 關鍵影格。**
- **Load Structure** — 重新開啟影片對話框，只標記階段 1 完成，沒有關鍵影格，適合想試完全不同風格時用。
- **Delete** — 移除任務與其檔案。

歷史紀錄上限 **20 筆**；舊的會連同檔案自動清除。

---

## 專案結構

```
sketchup-ai-render/
├── ai_render.rb               # 外掛進入點（向 SketchupExtension 註冊）
├── ai_render/
│   ├── main.rb                # 選單、工具列、模組載入
│   ├── settings.rb            # 持久化的個人設定（API key、提示詞、ffmpeg 路徑）
│   ├── capture.rb             # SketchUp 視口截圖工具
│   ├── api_client.rb          # OpenAI gpt-image-2 client（multipart upload、retry）
│   ├── recorder.rb            # 鏡頭狀態採樣 + 重播截圖、ffmpeg muxing
│   ├── fal_client.rb          # fal.ai queue API：上傳、提交、輪詢、續跑
│   ├── video_pipeline.rb      # 三階段協調器 + 歷史整合
│   ├── history.rb             # JSON 索引的任務儲存，自動清除
│   └── dialog.rb              # 全部 HtmlDialog UI（render / settings / video / history）
├── dist/
│   └── ai_render.rbz          # 預先打包的安裝檔
├── docs/
│   ├── spec.md                # 完整規格
│   └── vibe-coding-report.md  # 設計過程報告（人 ↔ AI 對話分析）
├── LICENSE                    # MIT
├── .gitignore
└── README.md                  # 本檔
```

---

## 架構一覽

```
┌─────────────────────────────────────────────────────────────────┐
│                         SketchUp Ruby                           │
│                                                                 │
│   recorder.rb ──── 每 150 ms 採樣鏡頭狀態                          │
│        │                                                        │
│        └──→ 逐影格 replay & write_image ──→ ffmpeg mp4           │
│                                                                 │
│   capture.rb ──── 視口截圖（Stage 1 single-frame）                │
│                                                                 │
│   api_client.rb ──── POST /v1/images/edits (multipart)          │
│                  ──── 5xx / 429 / 網路錯誤自動 retry              │
│                                                                 │
│   fal_client.rb ──── 1) PUT 到 fal storage                       │
│                  ──── 2) POST 到 queue.fal.run/{model}           │
│                  ──── 3) 輪詢 status_url（200/202）              │
│                  ──── 4) GET response_url，下載 mp4              │
│                                                                 │
│   history.rb    ──── ~/<temp>/ai_render/history/                │
│                       index.json + 每個任務一個資料夾              │
│                                                                 │
│   dialog.rb     ──── HtmlDialog (HTML/CSS/JS) <-> Ruby callbacks│
└─────────────────────────────────────────────────────────────────┘
              │                              │
              ▼                              ▼
       OpenAI gpt-image-2              fal.ai (Seedance 2.0)
```

---

## 限制

- **AI 不是像素精準。** `gpt-image-2` 是「重新詮釋」你的模型，而非「重現」它。窗戶位置、裝飾細節，甚至建築外形都可能漂移。請把輸出當概念視覺化，不是技術圖。
- **影格之間不一致。** 每張關鍵影格獨立生成，木紋、植物等細節彼此不會完全相符。Seedance 2.0 在最終影片中能撫平大部分差異，但仍會有偽影。
- **Seedance 硬上限。** 最終影片最長 15 秒。
- **fal.ai 結果保留期。** `request_id` 的結果只保留約 24 小時。超過後 resume 會失敗。
- **macOS / Windows 已測試。** Linux 版 SketchUp 並非 Trimble 官方支援；外掛程式碼有處理跨平台但未在 Linux 測試。

---

## 疑難排解

| 問題 | 可能原因 | 解法 |
|---|---|---|
| OpenAI 回 `403` | 組織未完成驗證 | 完成 [verification](https://help.openai.com/en/articles/10910291) |
| OpenAI 回 `500 server_error` | 暫時性錯誤 | 外掛會自動 retry 2 次（指數退避）。仍失敗代表 OpenAI 服務異常 — 看 [status.openai.com](https://status.openai.com) |
| fal.ai 回 `405` | URL 路徑不對 | 已處理 — 外掛採用 fal 回傳的 `status_url`，不自行組裝 |
| fal.ai 回「202 error」 | 誤判輪詢回應 | 已處理 — 202 代表 `IN_PROGRESS`，視為成功 |
| `ffmpeg not found` | 未安裝或不在 PATH | 安裝 ffmpeg，或在 Settings 貼完整路徑 |
| 最終影片在對話框中無法播放 | SketchUp 的 HtmlDialog 不一定能播 `file://` 影片 | 點「Show in Finder/Explorer」用系統播放器開 |
| 流程中途遺失進度 | 對話框關閉 / 網路斷線 | 開 **History** 找該任務，按 **Resume** 或 **Load Keyframes** |

---

## 開發備註

本外掛是與 Claude（Anthropic）在單一對話內協作建構。完整設計過程，包含人類判斷凌駕於 AI 建議的時刻，記錄於 `docs/vibe-coding-report.zh-TW.md`。

測試環境：
- SketchUp Pro 2024 / 2025（macOS 14+ 與 Windows 11）
- Ruby 2.7 / 3.x（隨 SketchUp 內建版本）
- ffmpeg 6.x

---

## 授權

MIT — 詳見 `LICENSE`。

本外掛使用第三方服務（OpenAI、fal.ai）。所有生成內容適用其各自的服務條款。
