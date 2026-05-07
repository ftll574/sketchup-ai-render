# 規格書 — AI Render for SketchUp

[English](spec.md) | [繁體中文](spec.zh-TW.md)

> **作者：** ftll574
> **狀態：** 已實作（v0.1）
> **最後更新：** 2026-05-07

## 1. 背景

傳統 SketchUp 渲染外掛（V-Ray、Enscape、Twilight、Thea）成熟但動輒上百美金，且需要深度設定知識：PBR 材質、光源配置、太陽方位、降噪參數等等。它們強大但學習曲線陡，迭代速度也慢。

進入 2025 年末 / 2026 年初，多模態 AI 模型（`gpt-image-2`、Seedance 2.0、Veo 3.1、Kling 3.0）已經能在 1 分鐘內，從 3D 視口截圖產出**雖然不物理精準、但視覺上具說服力**的渲染圖，完全不需要 PBR 設定。

本專案探討的是：是否可以用一個薄薄的 SketchUp 原生外掛，把這些 AI 服務串起來，提供有用的概念視覺化給「不是渲染專家」的使用者 — 主要是建築師、設計師、學生，在專案早期產出對客戶的視覺。

## 2. 目標

- **G1.** 一鍵 + 一個提示詞，把目前 SketchUp 視口渲染成擬真靜態圖。
- **G2.** 產出一段短篇電影級影片，動作跟隨使用者指定的鏡頭路徑、外觀為擬真風格。
- **G3.** 絕不讓使用者為同一個產物付兩次錢：每個會計費的 AI 輸出都會持久化、可續跑。
- **G4.** 以單一 `.rbz` 檔出貨，透過 SketchUp 標準 Extension Manager 安裝。
- **G5.** 全程在 SketchUp 內運作；不需安裝任何外部桌面程式（除了 `ffmpeg`）。

## 3. 非目標

- **NG1.** **不是**物理為基的渲染器。沒有光線追蹤、沒有光照模擬、沒有材質精準度。
- **NG2.** **不是**將材質回貼到模型的工具。AI 渲染不會修改 SketchUp 模型的材質。（已考慮並明確拒絕 — 見報告 §3。）
- **NG3.** **不是**長片影片工具。AI 影片上限為 15 秒（Seedance 限制）。
- **NG4.** **不是**離線工具。每次渲染都需要網路與外部 API credit。
- **NG5.** **不是**即時渲染器。每次輸出需 30 秒至數分鐘。

## 4. 使用者故事

| # | 我作為… | 想要… | 以便… |
|---|---|---|---|
| U1 | 建築師 | 用一個提示詞把當前 SketchUp 視角擬真地渲染出來 | 我能向客戶呈現空間質感而不必架 V-Ray |
| U2 | 設計師 | 在 SketchUp 中錄一段環繞建築的運鏡，並讓 AI 渲染那段動作 | 我能在 5 分鐘內為提案做出短片走查 |
| U3 | 業餘玩家 | 在同一視角間秒切換風格（黃金時刻 / 雨景 / 日式極簡） | 我能比較不同氛圍而不用重渲染 |
| U4 | 任何使用者 | 影片生成失敗時不必重付費就能恢復 | 暫時性 API 錯誤不會讓我損失 $2 |
| U5 | 任何使用者 | 用不同的最終提示詞重複利用已渲染的關鍵影格 | 我能迭代最終影片而不必為關鍵影格重渲染再付一次 |

## 5. 功能需求

### 5.1 單張圖渲染（FR-A）

- **FR-A1.** 提供標示為 **Single Render** 的選單項目與工具列按鈕。
- **FR-A2.** 對話框包含：風格 preset 下拉（≥6 個 preset）、預填 preset 內容的提示詞 textarea、**Start Render** 按鈕。
- **FR-A3.** 按下 Start：以 1536×1024 PNG 擷取當前視口，透過 `/v1/images/edits` 端點上傳到 OpenAI `gpt-image-2`，附上提示詞與選定的品質/尺寸。
- **FR-A4.** 結果直接在對話框內顯示，並提供 **Show in Finder/Explorer** 連結。
- **FR-A5.** 上次使用的提示詞與選定的 preset 跨會期保留。
- **FR-A6.** 對 HTTP 429 / 500 / 502 / 503 / 504 / 網路錯誤，自動重試最多 2 次（指數退避）。

### 5.2 電影級環繞影片（FR-B）

#### 階段 1 — 錄製（FR-B1）

- **FR-B1.1.** 提供 **Start Recording** 按鈕。錄製中每 150 ms 採樣鏡頭（eye、target、up、perspective、fov、aspect）。
- **FR-B1.2.** 顯示即時的經過時間與採樣計數。
- **FR-B1.3.** 提供 **Stop Recording** 按鈕。
- **FR-B1.4.** 停止後：依輸出影格頻率（24 fps）重播鏡頭採樣並逐影格截圖，再以 ffmpeg mux 成 `mp4`（`libx264`、`yuv420p`、CRF 20）。
- **FR-B1.5.** 產出可水平捲動的縮圖列，含 8–16 張縮圖（每秒 1.5 張，並設上下限）。縮圖隨 ffmpeg 抽影格進度逐一出現。
- **FR-B1.6.** 每張縮圖：單擊選為關鍵影格，雙擊開全螢幕燈箱預覽。

#### 階段 2 — 關鍵影格渲染（FR-B2）

- **FR-B2.1.** 使用者選擇 1–3 張縮圖。被選中的縮圖顯示編號徽章標示選擇順序。
- **FR-B2.2.** 風格 preset 與提示詞控件與 FR-A2 相同。
- **FR-B2.3.** **Render Keyframes** 按鈕。對每個選定時間戳：用 ffmpeg 從結構影片中抽出該影格，再送入 `gpt-image-2` 加上提示詞。
- **FR-B2.4.** 每張關鍵影格獨立容錯：若某張關鍵影格在重試後仍失敗，記錄失敗但其他繼續。階段 3 至少要 1 張成功才能進行。
- **FR-B2.5.** 已渲染的關鍵影格以三欄網格顯示；點任一張開全螢幕燈箱。

#### 階段 3 — 最終影片（FR-B3）

- **FR-B3.1.** 額外提示詞 textarea（選填）、時長下拉（`auto` / 5 / 8 / 10 / 15s）、長寬比下拉。
- **FR-B3.2.** **Generate Final Video** 按鈕。流程：
   1. 將結構影片與所有關鍵影格上傳到 fal.ai storage。
   2. POST 到 `queue.fal.run/bytedance/seedance-2.0/fast/reference-to-video`，帶 `image_urls`、`video_urls`、`prompt`、`resolution`、`duration`、`aspect_ratio`。
   3. 輪詢回傳的 `status_url`，直到 `COMPLETED`。
   4. 下載產出的 mp4。
- **FR-B3.3.** 自動產生的提示詞模板會引用上傳的媒體：
  > "Render the camera motion from `@Video1` in the photorealistic visual style of `@Image1, @Image2, @Image3`. Preserve the exact camera path and timing of `@Video1`. Do not change the geometry, layout, or composition. [Additional style guidance: ...]"
- **FR-B3.4.** 結果使用 inline `<video>` 播放器，並提供 **Show in Finder/Explorer** 退路。

### 5.3 歷史紀錄（FR-C）

- **FR-C1.** 在外掛資料目錄維護 `history/index.json` 索引，每個任務一個資料夾，存放 `structure.mp4`、`keyframe_N.png`、`final.mp4`。
- **FR-C2.** 任務在階段 1 開始時建立（影片流程）。後續每個階段更新同一筆任務紀錄，加入新的產物與 `stage` 欄位（`recording` → `structure_done` → `keyframes_partial` → `keyframes_done` → `submitting` → `fal_in_progress` → `completed` / `failed`）。
- **FR-C3.** 提交後 fal.ai 一回傳 `request_id`，**立刻持久化該 ID**（在開始輪詢之前）。這是失敗後續跑的關鍵。
- **FR-C4.** **History** 對話框由新到舊列出所有任務。每筆顯示：縮圖、stage 徽章、提示詞、錯誤（若有）、metadata（時長、解析度、fal id）、關鍵影格列。
- **FR-C5.** 每筆任務的動作：
   - **Play** — 以燈箱播放器開最終影片。
   - **Resume** — 以儲存的 `request_id` 對 fal.ai 重新輪詢，直接下載結果不再提交（不再扣費）。僅在 `fal_request_id` 已存在且 `final_video` 缺失時可用。
   - **Load Keyframes** — 開影片對話框，階段 1 與 2 標記為已完成，使用者可改變參數直接跳階段 3。
   - **Load Structure** — 開影片對話框，僅階段 1 已完成，使用者可重選關鍵影格。
   - **Delete** — 移除紀錄與檔案。
- **FR-C6.** 上限 20 筆；建立新任務時自動清除最舊的（連同檔案）。
- **FR-C7.** History 對話框顯示歷史目錄總體磁碟用量。

### 5.4 設定（FR-D）

- **FR-D1.** 持久化儲存：OpenAI API key、OpenAI 品質、OpenAI 圖片尺寸、fal.ai API key、fal.ai 解析度、ffmpeg 路徑。儲存使用 SketchUp 的 `read_default` / `write_default`（個人偏好）。
- **FR-D2.** API key 欄位為 `<input type="password">`。
- **FR-D3.** **Check ffmpeg** 按鈕，解析並回報執行檔路徑。

## 6. 非功能需求

| # | 需求 |
|---|---|
| NFR-1 | 安裝：單一 `.rbz` 壓縮檔，進入腳本在根目錄、模組資料夾在旁。 |
| NFR-2 | 跨平台：macOS（path handling、`open -R`）與 Windows（`explorer.exe /select`）。 |
| NFR-3 | 不附加 SketchUp Ruby 內建以外的 binary。ffmpeg 是使用者責任。 |
| NFR-4 | 全部 HTTP 透過標準函式庫 `Net::HTTP`（不需任何 native gem，因為 SketchUp Ruby 對打包限制嚴）。 |
| NFR-5 | OpenAI 上傳的 multipart form 編碼手動實作（不用 `multipart-post` gem）。 |
| NFR-6 | UI 對話框使用 `UI::HtmlDialog`（基於 Chromium，支援現代 HTML/CSS/JS）。 |
| NFR-7 | 長時操作不可阻塞 SketchUp UI thread — 使用 `UI.start_timer` 將 callback 更新與 HTTP 工作交錯。 |
| NFR-8 | 錯誤訊息必須可操作。401 應提示「檢查 API key」；403 應提及 OpenAI 驗證需求；405 應回報試過的 URL；以此類推。 |
| NFR-9 | API key 絕不被記錄，也絕不傳到對應供應商以外的任何地方。 |

## 7. 架構

### 7.1 模組佈局

```
ai_render.rb                  進入點（註冊 SketchupExtension）
ai_render/
├── main.rb                   選單／工具列註冊；模組載入器
├── settings.rb               設定 + 風格 preset + accessor
├── capture.rb                SketchUp 視口截圖
├── api_client.rb             OpenAI gpt-image-2 client
├── recorder.rb               鏡頭狀態採樣、replay 截圖、ffmpeg
├── fal_client.rb             fal.ai queue API client（上傳 + 提交 + 輪詢 + 續跑）
├── video_pipeline.rb         三階段協調器，整合歷史
├── history.rb                JSON 索引的任務儲存
└── dialog.rb                 全部 HtmlDialog UI（render / settings / video / history）
```

### 7.2 資料流 — 單張渲染

```
使用者按下 "Start Render"
  → capture.rb 擷取 /tmp/ai_render_capture_*.png（1536×1024）
  → api_client.rb 以 multipart POST 到 /v1/images/edits
    → 5xx/429/網路：等待後重試最多 2 次
  → 回傳 base64 解碼後存到 /tmp/ai_render_result_*.png
  → dialog.rb 以 data: URL 內嵌做 inline 預覽
```

### 7.3 資料流 — 環繞影片

```
[階段 1]
使用者開始錄製
  → recorder.rb 每 150 ms 採樣 (eye, target, up, fov, ...) 入陣列
使用者停止錄製
  → recorder.rb 依輸出影格內插，逐影格截圖 → ffmpeg mp4
  → video_pipeline.rb 呼叫 history.rb 建立任務、把 mp4 複製進歷史目錄
  → dialog.rb 漸進地抽出列縮圖

[階段 2]
使用者選時間戳並按下 Render Keyframes
  for 每個時間戳：
    → ffmpeg 從結構 mp4 抽出該影格
    → api_client.rb 將該影格送入 gpt-image-2 加上提示詞
    → 成功：history.rb 存 png；pipeline 更新 task.keyframes
    → 單張失敗：記錄失敗，繼續下一張

[階段 3]
使用者按 Generate Final Video
  → fal_client.rb 將每張 png 與結構 mp4 上傳到 fal storage（PUT 回傳公開 URL）
  → fal_client.rb POST 到 queue.fal.run/{model} 帶公開 URL 與提示詞
  → submit 回應到手：pipeline.rb 立刻把 fal_request_id 寫入歷史
  → fal_client.rb 每 2–5 秒輪詢 submit_response.status_url
    HTTP 200 配 status=COMPLETED：GET response_url 取得影片 URL
    HTTP 202 配 status=IN_PROGRESS / IN_QUEUE：繼續輪詢
    其他狀態碼：拋結構化錯誤
  → mp4 下載到 /tmp/，再複製進歷史目錄
  → pipeline.rb 設 task.stage = completed、final_video = path
```

### 7.4 續跑流程

```
使用者在 History 列點 Resume
  → video_pipeline.rb 呼叫 fal_client.resume_job(request_id, status_url, response_url)
  → fal_client.rb 跳過上傳與提交，直接對既有 request_id 輪詢
  → COMPLETED：下載、入歷史、更新任務
  → 超過 24 小時：fal 回 404；提示使用者需重跑
```

## 8. 技術選擇與理由

| 選擇 | 為何選這個、為何不選替代方案 |
|---|---|
| **Ruby 外掛（不用 C++ Extension SDK）** | SketchUp Ruby API 對「UI 重的工具」摩擦較低。C++ 只在我們需要在 process 內做重運算時才有意義，而我們不做（渲染都外包給 API）。 |
| 靜態圖與關鍵影格用 **OpenAI `gpt-image-2`** | 開發當下能取得的「image-edit（image-to-image with prompt）」品質最佳。考慮過：Stable Diffusion（要自架 GPU、無等價品質的代管 API）、Imagen 4（image edit 尚未開放公開 API）、Flux（無同等保真度的 image-edit 端點）。 |
| 影片生成用 **fal.ai** | 唯一暴露 Seedance 2.0 `reference-to-video` 端點（image + video reference 結合）的主要聚合器。OpenRouter 評估過但目前缺 `reference_videos` 輸入 — 見報告 §4。 |
| **Seedance 2.0 `fast/reference-to-video`** | 獨特地支援「參考影片」輸入用以約束動作。這正是「你的鏡頭路徑、AI 的外觀」的關鍵。Veo 3.1、Kling 3.0、Sora 2 只做 text-to-video 與 image-to-video，沒有「video-to-video 配獨立風格參考」。 |
| **採樣後重播**（不是即時截圖） | `view.write_image` 每次 100–300 ms — 對 24 fps 即時錄製太慢。把鏡頭狀態採樣到 RAM、150 ms 一筆很快，再用獨立 pass 重播時截圖。代價：輸出與使用者當下看到的不會像素相同，但動作平順。 |
| **歷史用 JSON + 檔案系統**（不用 SQLite） | SketchUp Ruby 沒有便利可用的 native gem，要打包複雜。JSON + 每任務一資料夾，對 20 筆上限夠用。 |
| OpenAI 上傳用**手寫 multipart 編碼** | 同上 — `multipart-post` 沒內建。我們的用法 30 行 Ruby 就夠。 |
| UI 用 **`UI::HtmlDialog`** | 內建 Chromium 面板。完整支援現代 HTML/CSS/JS、動畫、燈箱、async 模式。較舊的 `UI::WebDialog` 已棄用且跨平台行為不一致。 |

## 9. 限制與已知問題

- **AI 保真度漂移。** `gpt-image-2` 不會精確重現 SketchUp 幾何。窗戶位置、次要量體與裝飾可能位移。這是方法本質，不換不同模型類別不可能解決。
- **關鍵影格之間不一致。** 每張關鍵影格獨立生成。木紋、植物、反射面會差異。Seedance 2.0 在最終影片中能掩蓋大部分，但仍可能閃爍。
- **Seedance 15 秒上限。** 更長影片要鏈式生成，超出範圍。
- **fal.ai 24 小時結果保留。** 24 小時後 `request_id` 回 404，續跑會失敗。
- **gpt-image-2 驗證關卡。** 部分使用者在驗證 OpenAI 組織前會吃 403。
- **未針對 macOS retina 做特別調整。** 截圖採用 SketchUp 回報的視口像素比，多數設定下正確，但未在每種 retina 配置測試。

## 10. 已考慮但暫不納入（v0.1）

| 功能 | 狀態 | 理由 |
|---|---|---|
| AI 渲染 → 把材質回貼到 SketchUp | 拒絕 | 要 intrinsic image decomposition，遠超一日內可建構的範圍。見報告 §3。 |
| 用 OpenRouter 作為統一供應商 | 拒絕 | OpenRouter 影片 API 目前不支援 reference-video 輸入，會被迫退回 image-to-video，失去鏡頭路徑控制這個核心。見報告 §4。 |
| 用 SketchUp Scenes/Pages 錄製 | 拒絕 | 我們出貨的「引導式錄製」是使用者偏好。SketchUp Scenes 較確定但表達力較弱。 |
| SketchUp Extension Warehouse 的程式碼簽章 | 不在範圍 | 需提交給 Trimble。v0.1 以未簽章出貨可接受。 |
| 在地化 | 不在範圍 | 僅英文 UI。 |
| 成本儀表板 | 不在範圍 | 使用者自行查供應商儀表板。 |

## 11. 未來工作

- **多 take 錄製。** 錄好幾段短環繞、選最佳的、丟掉其他。
- **Seedance 2.0 standard tier**（1080p）作為 Settings 選項。
- **Veo 3.1 / Kling 3.0** 作為替代供應商，各自在 Settings 下拉中可選。
- **成本追蹤。** 在 History 視圖加總每筆任務的 API 費用。
- **本機截圖批次化** 以做更高 FPS 的結構影片。
- **更好的關鍵影格錯誤恢復。** 只重試失敗的時間戳，不重跑成功的。
