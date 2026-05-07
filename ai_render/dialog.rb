# ai_render/dialog.rb
# UI 對話框模組
#
# 包含三個對話框：
# 1. 渲染對話框（單張靜態渲染）
# 2. 設定對話框（API key 等）
# 3. 影片對話框（三階段運鏡 → 關鍵幀 → 最終影片）

require 'json'
require 'base64'

module AIRender
  module Dialog

    # 從本機檔案產出 base64 data URL，給 dialog 預覽
    def self.file_to_data_url(path, mime: 'image/png')
      return nil unless path && File.exist?(path)
      "data:#{mime};base64,#{Base64.strict_encode64(File.binread(path))}"
    end

    # ============================================================
    # 1. 靜態渲染對話框
    # ============================================================

    @render_dialog = nil

    def self.show_render_dialog
      unless Settings.api_key_configured?
        result = UI.messagebox("尚未設定 OpenAI API Key，是否前往設定？", MB_YESNO)
        show_settings_dialog if result == IDYES
        return
      end

      if @render_dialog && @render_dialog.visible?
        @render_dialog.bring_to_front
        return
      end

      @render_dialog = UI::HtmlDialog.new(
        dialog_title:    'AI Render — 渲染',
        preferences_key: 'AIRender_RenderDialog',
        scrollable:      true, resizable: true,
        width: 560, height: 720, min_width: 400, min_height: 500,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      @render_dialog.set_html(render_dialog_html)
      register_render_callbacks(@render_dialog)
      @render_dialog.show
    end

    def self.register_render_callbacks(dlg)
      dlg.add_action_callback('on_loaded') do |_ctx|
        settings_json = {
          'last_prompt'  => Settings.get('last_prompt'),
          'style_preset' => Settings.get('style_preset'),
          'presets'      => Settings::STYLE_PRESETS
        }.to_json
        dlg.execute_script("AIRender.init(#{settings_json});")
      end

      dlg.add_action_callback('on_render') do |_ctx, prompt, style_preset|
        Settings.set('last_prompt', prompt)
        Settings.set('style_preset', style_preset)
        run_static_render(dlg, prompt)
      end

      dlg.add_action_callback('on_show_file') do |_ctx, path|
        next unless path && File.exist?(path)
        if Sketchup.platform == :platform_win
          system(%Q(explorer.exe /select,"#{path.tr('/', '\\')}"))
        else
          system(%Q(open -R "#{path}"))
        end
      end

      dlg.set_on_closed { @render_dialog = nil }
    end

    def self.run_static_render(dlg, prompt)
      dlg.execute_script("AIRender.setStatus('1/3 截取 SketchUp 視窗...');")
      UI.start_timer(0.05, false) { do_static_render_steps(dlg, prompt) }
    end

    def self.do_static_render_steps(dlg, prompt)
      capture_path = Capture.capture_view(width: 1536, height: 1024)
      dlg.execute_script("AIRender.setStatus('2/3 上傳並等待 OpenAI 渲染（30-90 秒，遇暫時錯誤會自動重試）...');")

      UI.start_timer(0.05, false) do
        begin
          result_path = APIClient.render(image_path: capture_path, prompt: prompt)
          dlg.execute_script("AIRender.setStatus('3/3 完成！');")
          payload = {
            'image_url' => file_to_data_url(result_path),
            'file_path' => result_path
          }.to_json
          dlg.execute_script("AIRender.showResult(#{payload});")
          Capture.cleanup_old_files
        rescue => e
          dlg.execute_script("AIRender.setError(#{e.message.to_json});")
        end
      end
    end

    # ============================================================
    # 2. 設定對話框
    # ============================================================

    @settings_dialog = nil

    def self.show_settings_dialog
      if @settings_dialog && @settings_dialog.visible?
        @settings_dialog.bring_to_front
        return
      end

      @settings_dialog = UI::HtmlDialog.new(
        dialog_title:    'AI Render — 設定',
        preferences_key: 'AIRender_SettingsDialog',
        scrollable: true, resizable: true,
        width: 520, height: 720,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      @settings_dialog.set_html(settings_dialog_html)

      @settings_dialog.add_action_callback('on_loaded') do |_ctx|
        json = Settings.all.to_json
        @settings_dialog.execute_script("AIRender.initSettings(#{json});")
      end

      @settings_dialog.add_action_callback('on_save') do |_ctx, settings_json|
        data = JSON.parse(settings_json)
        data.each { |k, v| Settings.set(k, v) }
        @settings_dialog.execute_script("AIRender.showSaved();")
      end

      @settings_dialog.add_action_callback('on_check_ffmpeg') do |_ctx|
        ff = Recorder.ffmpeg_executable
        msg = ff ? "✓ 找到 ffmpeg：#{ff}" : "✗ 找不到 ffmpeg。請安裝後在「ffmpeg 路徑」填入完整路徑。"
        @settings_dialog.execute_script("AIRender.showFfmpegResult(#{msg.to_json});")
      end

      @settings_dialog.set_on_closed { @settings_dialog = nil }
      @settings_dialog.show
    end

    # ============================================================
    # 3. 影片對話框
    # ============================================================

    @video_dialog = nil

    def self.show_video_dialog(load_task_id: nil, load_mode: :keyframes)
      missing = []
      missing << 'OpenAI API Key' unless Settings.api_key_configured?
      missing << 'fal.ai API Key' unless Settings.fal_api_key_configured?

      unless missing.empty?
        result = UI.messagebox("尚未設定：#{missing.join(', ')}\n是否前往設定？", MB_YESNO)
        show_settings_dialog if result == IDYES
        return
      end

      unless Recorder.ffmpeg_executable
        UI.messagebox("找不到 ffmpeg。請至 https://ffmpeg.org 安裝後再試，或在「設定」填入 ffmpeg 完整路徑。")
        return
      end

      if @video_dialog && @video_dialog.visible?
        @video_dialog.bring_to_front
        # 已開啟的對話框若有要載入的歷史，發送載入訊號
        if load_task_id
          push_load_to_video_dialog(load_task_id, load_mode)
        end
        return
      end

      VideoPipeline.reset

      # 如果指定要載入歷史，先 reset 再 load
      if load_task_id
        begin
          VideoPipeline.load_from_history(load_task_id, mode: load_mode)
        rescue => e
          UI.messagebox("載入歷史任務失敗：#{e.message}")
          return
        end
      end

      @video_dialog = UI::HtmlDialog.new(
        dialog_title:    'AI Render — 環繞影片',
        preferences_key: 'AIRender_VideoDialog',
        scrollable: true, resizable: true,
        width: 640, height: 820, min_width: 500, min_height: 600,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      @video_dialog.set_html(video_dialog_html)
      register_video_callbacks(@video_dialog, load_task_id: load_task_id, load_mode: load_mode)
      @video_dialog.show
    end

    # 把歷史載入狀態 push 給已開啟的影片對話框
    def self.push_load_to_video_dialog(task_id, mode)
      return unless @video_dialog && @video_dialog.visible?
      task = History.find(task_id)
      return unless task

      VideoPipeline.load_from_history(task_id, mode: mode)
      send_loaded_state_to_dialog(@video_dialog, task, mode)
    end

    def self.send_loaded_state_to_dialog(dlg, task, mode)
      task_id = task['id']
      duration = task['duration'].to_f

      payload = {
        'duration'      => duration.round(2),
        'prompt'        => task['prompt'],
        'extra_prompt'  => task['extra_prompt'],
        'has_keyframes' => mode == :keyframes && Array(task['keyframes']).any?
      }

      # 重新擷取結構影片的縮圖 gallery
      structure = VideoPipeline.structure_video_path
      if structure && File.exist?(structure)
        n_thumbs = [[(duration * 1.5).round, 8].max, 16].min
        thumbs = []
        n_thumbs.times do |i|
          ratio = 0.05 + (0.90 * i / [n_thumbs - 1, 1].max.to_f)
          t = (ratio * duration).round(2)
          begin
            tp = Recorder.extract_frame_at(structure, t)
            thumbs << { 'time' => t, 'data_url' => file_to_data_url(tp) }
          rescue
            # 忽略單張失敗
          end
        end
        payload['thumbs'] = thumbs
      end

      # 已渲染的關鍵幀（如果有）
      if mode == :keyframes
        kfs = VideoPipeline.keyframe_paths
        payload['keyframes'] = kfs.map { |p| { 'data_url' => file_to_data_url(p), 'path' => p } }
        payload['keyframe_times'] = task['keyframe_times']
      end

      dlg.execute_script("AIRender.loadFromHistory(#{payload.to_json});")
    end

    def self.register_video_callbacks(dlg, load_task_id: nil, load_mode: :keyframes)
      dlg.add_action_callback('on_loaded') do |_ctx|
        init_data = {
          'last_prompt'  => Settings.get('last_prompt'),
          'style_preset' => Settings.get('style_preset'),
          'presets'      => Settings::STYLE_PRESETS
        }.to_json
        dlg.execute_script("AIRender.init(#{init_data});")

        # 如果是從歷史載入開啟，推送載入狀態（讓 UI 跳到正確的階段）
        if load_task_id
          task = History.find(load_task_id)
          send_loaded_state_to_dialog(dlg, task, load_mode) if task
        end
      end

      # ----- Stage 1: 錄製 -----
      dlg.add_action_callback('on_start_recording') do |_ctx|
        begin
          VideoPipeline.start_recording(on_update: ->(elapsed, count) {
            payload = { 'elapsed' => elapsed.round(1), 'count' => count }.to_json
            dlg.execute_script("AIRender.onRecordingTick(#{payload});")
          })
          dlg.execute_script("AIRender.onRecordingStarted();")
        rescue => e
          dlg.execute_script("AIRender.setError(#{e.message.to_json});")
        end
      end

      dlg.add_action_callback('on_stop_recording') do |_ctx|
        begin
          VideoPipeline.stop_recording
          duration = VideoPipeline.recorded_duration
          dlg.execute_script("AIRender.setStage1Status('正在合成結構影片...', 'spinner');")

          UI.start_timer(0.1, false) do
            begin
              VideoPipeline.build_structure_video(on_progress: ->(cur, total) {
                msg = "渲染結構影片幀 #{cur}/#{total}"
                dlg.execute_script("AIRender.setStage1Status(#{msg.to_json}, 'spinner');")
              })

              video_path = VideoPipeline.structure_video_path

              # Gallery：每秒約 1.5 張縮圖，最少 8 張、最多 16 張
              n_thumbs = [[(duration * 1.5).round, 8].max, 16].min
              thumbs   = []

              # 均勻分布在 5%~95% 區間（避開頭尾可能黑幀）
              n_thumbs.times do |i|
                ratio = 0.05 + (0.90 * i / [n_thumbs - 1, 1].max.to_f)
                t     = (ratio * duration).round(2)
                begin
                  thumb = Recorder.extract_frame_at(video_path, t)
                  thumbs << { 'time' => t, 'data_url' => file_to_data_url(thumb) }
                  # 即時推送縮圖讓 UI 漸進顯示
                  push = { 'index' => i, 'total' => n_thumbs, 'thumb' => thumbs.last }.to_json
                  dlg.execute_script("AIRender.appendThumb(#{push});")
                rescue
                  # 忽略單張失敗
                end
              end

              payload = { 'duration' => duration.round(2), 'thumbs' => thumbs }.to_json
              dlg.execute_script("AIRender.onStructureReady(#{payload});")
            rescue => e
              dlg.execute_script("AIRender.setError(#{e.message.to_json});")
            end
          end
        rescue => e
          dlg.execute_script("AIRender.setError(#{e.message.to_json});")
        end
      end

      # ----- Stage 2: 渲染關鍵幀 -----
      dlg.add_action_callback('on_render_keyframes') do |_ctx, times_json, prompt|
        times = JSON.parse(times_json).map(&:to_f)
        Settings.set('last_prompt', prompt)

        UI.start_timer(0.1, false) do
          begin
            result = VideoPipeline.render_keyframes(
              times:  times,
              prompt: prompt,
              on_progress: ->(cur, total, msg) {
                pl = { 'current' => cur, 'total' => total, 'message' => msg }.to_json
                dlg.execute_script("AIRender.onKeyframeProgress(#{pl});")
              }
            )

            paths    = result[:paths]
            failures = result[:failures] || []

            payload = {
              'keyframes' => paths.map { |p| { 'data_url' => file_to_data_url(p), 'path' => p } },
              'failures' => failures.map { |f| { 'time' => f[:time], 'error' => f[:error] } }
            }.to_json
            dlg.execute_script("AIRender.onKeyframesReady(#{payload});")
          rescue => e
            dlg.execute_script("AIRender.setError(#{e.message.to_json});")
          end
        end
      end

      # ----- Stage 3: 最終影片 -----
      dlg.add_action_callback('on_generate_final') do |_ctx, extra_prompt, resolution, duration, aspect|
        UI.start_timer(0.1, false) do
          begin
            final = VideoPipeline.generate_final_video(
              extra_prompt: extra_prompt,
              resolution:   resolution,
              duration:     duration,
              aspect_ratio: aspect,
              on_status: ->(msg) {
                dlg.execute_script("AIRender.setStage3Status(#{msg.to_json}, 'spinner');")
              }
            )

            payload = { 'file_path' => final }.to_json
            dlg.execute_script("AIRender.onFinalReady(#{payload});")
          rescue => e
            dlg.execute_script("AIRender.setError(#{e.message.to_json});")
          end
        end
      end

      dlg.add_action_callback('on_show_file') do |_ctx, path|
        next unless path && File.exist?(path)
        if Sketchup.platform == :platform_win
          system(%Q(explorer.exe /select,"#{path.tr('/', '\\')}"))
        else
          system(%Q(open -R "#{path}"))
        end
      end

      dlg.set_on_closed { @video_dialog = nil }
    end

    # ============================================================
    # 4. 歷史紀錄對話框
    # ============================================================

    @history_dialog = nil

    def self.show_history_dialog
      if @history_dialog && @history_dialog.visible?
        @history_dialog.bring_to_front
        @history_dialog.execute_script("AIRender.refresh();")
        return
      end

      @history_dialog = UI::HtmlDialog.new(
        dialog_title:    'AI Render — 歷史紀錄',
        preferences_key: 'AIRender_HistoryDialog',
        scrollable: true, resizable: true,
        width: 720, height: 800, min_width: 500, min_height: 500,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      @history_dialog.set_html(history_dialog_html)
      register_history_callbacks(@history_dialog)
      @history_dialog.show
    end

    def self.register_history_callbacks(dlg)
      dlg.add_action_callback('on_loaded') do |_ctx|
        send_history_list(dlg)
      end

      dlg.add_action_callback('on_refresh') do |_ctx|
        send_history_list(dlg)
      end

      dlg.add_action_callback('on_delete') do |_ctx, task_id|
        History.delete_task(task_id)
        send_history_list(dlg)
      end

      dlg.add_action_callback('on_show_file') do |_ctx, path|
        next unless path && File.exist?(path)
        if Sketchup.platform == :platform_win
          system(%Q(explorer.exe /select,"#{path.tr('/', '\\')}"))
        else
          system(%Q(open -R "#{path}"))
        end
      end

      # 用關鍵幀載入到影片對話框 → 直接做 Stage 3
      dlg.add_action_callback('on_load_keyframes') do |_ctx, task_id|
        task = History.find(task_id)
        next unless task

        unless Array(task['keyframes']).any?
          dlg.execute_script("alert('此任務沒有可用的關鍵幀');")
          next
        end

        show_video_dialog(load_task_id: task_id, load_mode: :keyframes)
      end

      # 用結構影片載入 → 重做 Stage 2 + 3
      dlg.add_action_callback('on_load_structure') do |_ctx, task_id|
        task = History.find(task_id)
        next unless task

        unless task['structure_video']
          dlg.execute_script("alert('此任務沒有結構影片');")
          next
        end

        show_video_dialog(load_task_id: task_id, load_mode: :structure)
      end

      # 續傳 fal 任務
      dlg.add_action_callback('on_resume') do |_ctx, task_id|
        task = History.find(task_id)
        next unless task

        unless task['fal_request_id'] && !task['fal_request_id'].empty?
          dlg.execute_script("alert('此任務沒有 fal request_id 可續傳');")
          next
        end

        dlg.execute_script("AIRender.setResumeStatus(#{task_id.to_json}, '續傳中...');")

        UI.start_timer(0.1, false) do
          begin
            VideoPipeline.resume_fal_task(task_id, on_status: ->(msg) {
              dlg.execute_script("AIRender.setResumeStatus(#{task_id.to_json}, #{msg.to_json});")
            })
            send_history_list(dlg)
            dlg.execute_script("AIRender.setResumeStatus(#{task_id.to_json}, '✓ 續傳完成');")
          rescue => e
            dlg.execute_script("AIRender.setResumeStatus(#{task_id.to_json}, '錯誤：' + #{e.message.to_json}, true);")
          end
        end
      end

      dlg.set_on_closed { @history_dialog = nil }
    end

    def self.send_history_list(dlg)
      summaries = History.all_summaries.map do |s|
        # 把所有檔案路徑轉成 base64 data URL（縮圖小，不會太大）
        thumb = s['thumb_path'] ? file_to_data_url(s['thumb_path']) : nil
        kfs   = (s['keyframe_paths'] || []).map { |p| file_to_data_url(p) }
        {
          'id'              => s['id'],
          'created_at'      => s['created_at'],
          'stage'           => s['stage'],
          'prompt'          => s['prompt'],
          'extra_prompt'    => s['extra_prompt'],
          'duration'        => s['duration'],
          'keyframe_times'  => s['keyframe_times'],
          'fal_request_id'  => s['fal_request_id'],
          'resolution'      => s['resolution'],
          'aspect_ratio'    => s['aspect_ratio'],
          'error'           => s['error'],
          'has_structure'   => s['has_structure'],
          'has_keyframes'   => s['has_keyframes'],
          'has_final'       => s['has_final'],
          'final_path'      => s['final_path'],
          'structure_path'  => s['structure_path'],
          'thumb_url'       => thumb,
          'keyframe_urls'   => kfs
        }
      end

      payload = {
        'tasks' => summaries,
        'total_size' => History.format_size(History.total_size_bytes),
        'max_tasks' => History::MAX_TASKS
      }.to_json
      dlg.execute_script("AIRender.renderList(#{payload});")
    end

    # ============================================================
    # HTML：靜態渲染對話框
    # ============================================================

    def self.render_dialog_html
      <<~HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>
          *{box-sizing:border-box}
          body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:16px;background:#f5f5f7;color:#1d1d1f;font-size:13px}
          h2{margin:0 0 12px 0;font-size:16px}
          label{display:block;margin-top:12px;font-weight:600}
          select,textarea,input[type="text"]{width:100%;padding:8px;margin-top:4px;border:1px solid #d2d2d7;border-radius:6px;font-size:13px;font-family:inherit;background:white}
          textarea{resize:vertical;min-height:80px}
          button{padding:10px 20px;margin-top:16px;background:#007aff;color:white;border:none;border-radius:6px;font-size:14px;font-weight:600;cursor:pointer;width:100%}
          button:hover{background:#0051d5}button:disabled{background:#999;cursor:not-allowed}
          .status{margin-top:16px;padding:12px;background:#fff;border-radius:6px;border:1px solid #d2d2d7;min-height:20px}
          .status.error{background:#ffe8e8;border-color:#ff3b30;color:#c00}
          .status.success{background:#e8f8e8;border-color:#34c759}
          .result-image{margin-top:12px;width:100%;border-radius:6px;border:1px solid #d2d2d7}
          .file-link{display:inline-block;margin-top:8px;color:#007aff;cursor:pointer;text-decoration:underline;font-size:12px}
          .hint{font-size:11px;color:#6e6e73;margin-top:4px}
          .spinner{display:inline-block;width:12px;height:12px;border:2px solid #ccc;border-top-color:#007aff;border-radius:50%;animation:spin 0.8s linear infinite;margin-right:8px;vertical-align:middle}
          @keyframes spin{to{transform:rotate(360deg)}}
        </style></head>
        <body>
          <h2>AI Render — 單張渲染</h2>
          <label for="preset">風格預設</label>
          <select id="preset" onchange="AIRender.onPresetChange()"></select>
          <label for="prompt">Prompt</label>
          <textarea id="prompt" rows="4"></textarea>
          <div class="hint">提示：用英文 prompt 效果通常較好。</div>
          <button id="render-btn" onclick="AIRender.onRenderClick()">開始渲染</button>
          <div id="status" class="status" style="display:none;"></div>
          <div id="result-area"></div>
          <script>
            window.AIRender = {
              presets: {},
              init: function(d) {
                this.presets = d.presets;
                var sel = document.getElementById('preset');
                sel.innerHTML = '';
                Object.keys(this.presets).forEach(function(k) {
                  var o = document.createElement('option');
                  o.value = k; o.textContent = AIRender.presets[k].name;
                  sel.appendChild(o);
                });
                sel.value = d.style_preset || Object.keys(this.presets)[0];
                document.getElementById('prompt').value = d.last_prompt || '';
              },
              onPresetChange: function() {
                var k = document.getElementById('preset').value;
                if (this.presets[k]) document.getElementById('prompt').value = this.presets[k].prompt;
              },
              onRenderClick: function() {
                var p = document.getElementById('prompt').value.trim();
                var pr = document.getElementById('preset').value;
                if (!p) { alert('請輸入 prompt'); return; }
                document.getElementById('render-btn').disabled = true;
                document.getElementById('result-area').innerHTML = '';
                this.setStatus('準備中...');
                sketchup.on_render(p, pr);
              },
              setStatus: function(m) {
                var e = document.getElementById('status');
                e.style.display = 'block'; e.className = 'status';
                e.innerHTML = '<span class="spinner"></span>' + m;
              },
              setError: function(m) {
                var e = document.getElementById('status');
                e.style.display = 'block'; e.className = 'status error';
                e.textContent = '錯誤：' + m;
                document.getElementById('render-btn').disabled = false;
              },
              showResult: function(p) {
                var e = document.getElementById('status');
                e.style.display = 'block'; e.className = 'status success';
                e.textContent = '✓ 渲染完成';
                var a = document.getElementById('result-area');
                a.innerHTML = '';
                var img = document.createElement('img');
                img.src = p.image_url; img.className = 'result-image';
                a.appendChild(img);
                var l = document.createElement('div');
                l.className = 'file-link';
                l.textContent = '在檔案總管中顯示：' + p.file_path;
                l.onclick = function() { sketchup.on_show_file(p.file_path); };
                a.appendChild(l);
                document.getElementById('render-btn').disabled = false;
              }
            };
            window.addEventListener('load', function() { sketchup.on_loaded(); });
          </script>
        </body></html>
      HTML
    end

    # ============================================================
    # HTML：設定對話框
    # ============================================================

    def self.settings_dialog_html
      <<~HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>
          *{box-sizing:border-box}
          body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:16px;background:#f5f5f7;color:#1d1d1f;font-size:13px}
          h2{margin:0 0 4px 0;font-size:16px}
          h3{margin:20px 0 8px 0;font-size:14px;padding-bottom:6px;border-bottom:1px solid #d2d2d7}
          .subtitle{color:#6e6e73;margin-bottom:8px;font-size:12px}
          label{display:block;margin-top:14px;font-weight:600}
          input[type="text"],input[type="password"],select{width:100%;padding:8px;margin-top:4px;border:1px solid #d2d2d7;border-radius:6px;font-size:13px;background:white}
          .hint{font-size:11px;color:#6e6e73;margin-top:4px;line-height:1.4}
          button{padding:10px 20px;margin-top:20px;background:#007aff;color:white;border:none;border-radius:6px;font-size:14px;font-weight:600;cursor:pointer;width:100%}
          button.secondary{background:#e8e8ed;color:#1d1d1f;margin-top:8px}
          button:hover{opacity:0.9}
          .saved{margin-top:12px;padding:8px;background:#e8f8e8;border:1px solid #34c759;border-radius:6px;color:#1a7d3a;display:none}
          .row{display:flex;gap:12px}.row>div{flex:1}
          .ffmpeg-result{margin-top:8px;padding:8px;border-radius:6px;font-size:12px;display:none}
          .ffmpeg-result.ok{background:#e8f8e8;color:#1a7d3a}
          .ffmpeg-result.fail{background:#ffe8e8;color:#c00}
        </style></head>
        <body>
          <h2>設定</h2>
          <div class="subtitle">設定會儲存在 SketchUp 偏好檔，下次開啟仍保留。</div>

          <h3>OpenAI（單張渲染 + 關鍵幀）</h3>
          <label for="api_key">OpenAI API Key</label>
          <input type="password" id="api_key" placeholder="sk-...">
          <div class="hint">建立：platform.openai.com/api-keys。使用 gpt-image-2 需先完成組織驗證。</div>

          <div class="row">
            <div>
              <label for="quality">品質</label>
              <select id="quality">
                <option value="low">low（便宜）</option>
                <option value="medium">medium</option>
                <option value="high">high（最好）</option>
              </select>
            </div>
            <div>
              <label for="size">尺寸</label>
              <select id="size">
                <option value="1024x1024">1024×1024</option>
                <option value="1536x1024">1536×1024</option>
                <option value="1024x1536">1024×1536</option>
              </select>
            </div>
          </div>

          <h3>fal.ai（影片生成）</h3>
          <label for="fal_api_key">fal.ai API Key</label>
          <input type="password" id="fal_api_key" placeholder="key id : key secret">
          <div class="hint">建立：fal.ai/dashboard/keys。會用於 Seedance 2.0 等影片模型。</div>

          <label for="video_resolution">影片解析度</label>
          <select id="video_resolution">
            <option value="480p">480p（最便宜）</option>
            <option value="720p">720p（推薦）</option>
            <option value="1080p">1080p</option>
          </select>

          <h3>ffmpeg（必要）</h3>
          <label for="ffmpeg_path">ffmpeg 路徑（留空用系統 PATH）</label>
          <input type="text" id="ffmpeg_path" placeholder="例如 /usr/local/bin/ffmpeg 或 C:\\ffmpeg\\bin\\ffmpeg.exe">
          <div class="hint">沒裝請至 ffmpeg.org 下載。Mac: brew install ffmpeg</div>
          <button class="secondary" onclick="sketchup.on_check_ffmpeg()">檢查 ffmpeg</button>
          <div id="ffmpeg-result" class="ffmpeg-result"></div>

          <button onclick="AIRender.onSave()">儲存全部</button>
          <div id="saved" class="saved">✓ 已儲存</div>

          <script>
            window.AIRender = {
              initSettings: function(s) {
                document.getElementById('api_key').value = s.api_key || '';
                document.getElementById('quality').value = s.quality || 'medium';
                document.getElementById('size').value = s.size || '1536x1024';
                document.getElementById('fal_api_key').value = s.fal_api_key || '';
                document.getElementById('video_resolution').value = s.video_resolution || '720p';
                document.getElementById('ffmpeg_path').value = s.ffmpeg_path || '';
              },
              onSave: function() {
                var d = {
                  api_key:          document.getElementById('api_key').value.trim(),
                  quality:          document.getElementById('quality').value,
                  size:             document.getElementById('size').value,
                  fal_api_key:      document.getElementById('fal_api_key').value.trim(),
                  video_resolution: document.getElementById('video_resolution').value,
                  ffmpeg_path:      document.getElementById('ffmpeg_path').value.trim()
                };
                sketchup.on_save(JSON.stringify(d));
              },
              showSaved: function() {
                var e = document.getElementById('saved');
                e.style.display = 'block';
                setTimeout(function() { e.style.display = 'none'; }, 2000);
              },
              showFfmpegResult: function(msg) {
                var e = document.getElementById('ffmpeg-result');
                e.style.display = 'block';
                e.className = 'ffmpeg-result ' + (msg.indexOf('✓') >= 0 ? 'ok' : 'fail');
                e.textContent = msg;
              }
            };
            window.addEventListener('load', function() { sketchup.on_loaded(); });
          </script>
        </body></html>
      HTML
    end

    # ============================================================
    # HTML：影片三階段對話框
    # ============================================================

    def self.video_dialog_html
      <<~HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>
          *{box-sizing:border-box}
          body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:16px;background:#f5f5f7;color:#1d1d1f;font-size:13px}
          h2{margin:0 0 4px 0;font-size:16px}
          .subtitle{color:#6e6e73;margin-bottom:16px;font-size:12px}
          .stage{background:white;border:1px solid #d2d2d7;border-radius:8px;padding:14px;margin-bottom:12px;opacity:0.5;transition:opacity 0.2s}
          .stage.active{opacity:1;border-color:#007aff;box-shadow:0 0 0 2px rgba(0,122,255,0.1)}
          .stage.done{opacity:1;border-color:#34c759}
          .stage h3{margin:0 0 8px 0;font-size:14px;display:flex;align-items:center;gap:8px}
          .stage-num{display:inline-flex;align-items:center;justify-content:center;width:22px;height:22px;border-radius:50%;background:#e8e8ed;color:#6e6e73;font-size:12px;font-weight:700}
          .stage.active .stage-num{background:#007aff;color:white}
          .stage.done .stage-num{background:#34c759;color:white}
          label{display:block;margin-top:10px;font-weight:600;font-size:12px}
          select,textarea,input[type="text"],input[type="number"]{width:100%;padding:7px;margin-top:4px;border:1px solid #d2d2d7;border-radius:5px;font-size:12px;font-family:inherit;background:white}
          textarea{resize:vertical;min-height:60px}
          button{padding:8px 16px;margin-top:10px;background:#007aff;color:white;border:none;border-radius:5px;font-size:13px;font-weight:600;cursor:pointer}
          button.full{width:100%}
          button.danger{background:#ff3b30}
          button:disabled{background:#999;cursor:not-allowed;opacity:0.6}
          .hint{font-size:10px;color:#6e6e73;margin-top:3px}
          .status{margin-top:10px;padding:8px;background:#f0f0f5;border-radius:5px;font-size:12px;min-height:18px}
          .status.error{background:#ffe8e8;color:#c00}
          .status.success{background:#e8f8e8;color:#1a7d3a}
          .recording-info{display:flex;justify-content:space-between;align-items:center;background:#fff5e6;padding:10px;border-radius:5px;margin-top:8px;font-variant-numeric:tabular-nums}
          .pulsing{display:inline-block;width:8px;height:8px;background:#ff3b30;border-radius:50%;margin-right:6px;animation:pulse 1s ease-in-out infinite}
          @keyframes pulse{0%,100%{opacity:1}50%{opacity:0.3}}
          .spinner{display:inline-block;width:10px;height:10px;border:2px solid #ccc;border-top-color:#007aff;border-radius:50%;animation:spin 0.8s linear infinite;margin-right:6px;vertical-align:middle}
          @keyframes spin{to{transform:rotate(360deg)}}
          .thumbs-gallery{position:relative;margin-top:8px}
          .thumbs-scroll{display:flex;gap:6px;overflow-x:auto;padding-bottom:8px;scroll-behavior:smooth;scrollbar-width:thin}
          .thumbs-scroll::-webkit-scrollbar{height:8px}
          .thumbs-scroll::-webkit-scrollbar-track{background:#e8e8ed;border-radius:4px}
          .thumbs-scroll::-webkit-scrollbar-thumb{background:#b0b0b8;border-radius:4px}
          .thumbs-scroll::-webkit-scrollbar-thumb:hover{background:#909098}
          .thumb{position:relative;flex:0 0 140px;border:2px solid transparent;border-radius:5px;overflow:hidden;cursor:pointer;background:#000;transition:transform 0.1s}
          .thumb:hover{transform:translateY(-2px)}
          .thumb img{width:100%;display:block;aspect-ratio:16/9;object-fit:cover;pointer-events:none}
          .thumb.selected{border-color:#007aff;box-shadow:0 0 0 2px rgba(0,122,255,0.3)}
          .thumb-time{position:absolute;bottom:0;left:0;right:0;background:rgba(0,0,0,0.7);color:white;font-size:10px;padding:2px 4px;text-align:center;font-variant-numeric:tabular-nums}
          .thumb-badge{position:absolute;top:4px;right:4px;background:#007aff;color:white;border-radius:50%;width:20px;height:20px;display:none;align-items:center;justify-content:center;font-size:11px;font-weight:700}
          .thumb.selected .thumb-badge{display:flex}
          .gallery-hint{font-size:10px;color:#6e6e73;margin-top:4px;text-align:center}
          .scroll-btn{position:absolute;top:50%;transform:translateY(-50%);background:rgba(255,255,255,0.95);border:1px solid #d2d2d7;border-radius:50%;width:28px;height:28px;cursor:pointer;display:flex;align-items:center;justify-content:center;font-size:14px;color:#1d1d1f;box-shadow:0 2px 4px rgba(0,0,0,0.1);z-index:2;padding:0;margin:0}
          .scroll-btn:hover{background:white}
          .scroll-btn.left{left:-4px}
          .scroll-btn.right{right:-4px}
          .keyframe-result{display:grid;grid-template-columns:repeat(3,1fr);gap:6px;margin-top:8px}
          .keyframe-result .kf-item{position:relative;cursor:pointer;border-radius:5px;overflow:hidden;border:1px solid #d2d2d7;transition:transform 0.1s}
          .keyframe-result .kf-item:hover{transform:translateY(-2px);border-color:#007aff}
          .keyframe-result img{width:100%;display:block;aspect-ratio:16/9;object-fit:cover}
          .kf-zoom-icon{position:absolute;top:4px;right:4px;background:rgba(0,0,0,0.6);color:white;border-radius:4px;padding:2px 5px;font-size:10px;opacity:0;transition:opacity 0.15s}
          .keyframe-result .kf-item:hover .kf-zoom-icon{opacity:1}
          /* Lightbox */
          .lightbox{position:fixed;top:0;left:0;right:0;bottom:0;background:rgba(0,0,0,0.92);z-index:9999;display:none;align-items:center;justify-content:center;cursor:zoom-out;padding:24px}
          .lightbox.show{display:flex;animation:fadeIn 0.15s ease}
          @keyframes fadeIn{from{opacity:0}to{opacity:1}}
          .lightbox img{max-width:100%;max-height:100%;border-radius:6px;box-shadow:0 4px 24px rgba(0,0,0,0.5)}
          .lightbox-close{position:absolute;top:16px;right:20px;color:white;font-size:28px;cursor:pointer;line-height:1;font-weight:300;width:36px;height:36px;display:flex;align-items:center;justify-content:center;border-radius:50%;background:rgba(255,255,255,0.1)}
          .lightbox-close:hover{background:rgba(255,255,255,0.2)}
          .lightbox-caption{position:absolute;bottom:16px;left:50%;transform:translateX(-50%);color:white;background:rgba(0,0,0,0.5);padding:6px 14px;border-radius:14px;font-size:12px}
          .row{display:flex;gap:8px}.row>div{flex:1}
          video{width:100%;border-radius:6px;margin-top:8px;background:#000}
          .file-link{display:inline-block;margin-top:6px;color:#007aff;cursor:pointer;text-decoration:underline;font-size:11px}
          .progress{height:6px;background:#e8e8ed;border-radius:3px;overflow:hidden;margin-top:6px}
          .progress-bar{height:100%;background:#007aff;width:0;transition:width 0.2s}
        </style></head>
        <body>
          <h2>環繞影片</h2>
          <div class="subtitle">三步驟：錄製 SketchUp 運鏡 → AI 渲染關鍵幀 → 生成最終影片</div>

          <!-- Stage 1 -->
          <div id="stage1" class="stage active">
            <h3><span class="stage-num">1</span>錄製運鏡</h3>
            <div class="hint">按「開始錄製」後，回到 SketchUp 用 Orbit/Pan/Zoom 工具自由運鏡。完成後按「停止錄製」。</div>

            <div id="record-controls">
              <button id="start-rec-btn" class="full" onclick="AIRender.onStartRec()">● 開始錄製</button>
            </div>

            <div id="recording-info" class="recording-info" style="display:none">
              <span><span class="pulsing"></span><span id="rec-elapsed">0.0s</span></span>
              <span>樣本：<span id="rec-count">0</span></span>
              <button class="danger" style="margin-top:0;padding:4px 10px;font-size:11px" onclick="AIRender.onStopRec()">停止錄製</button>
            </div>

            <div id="stage1-status" class="status" style="display:none"></div>

            <div id="structure-preview" style="display:none">
              <div class="hint" style="margin-top:10px">結構影片完成（時長 <span id="rec-duration"></span>s）。<strong>橫向滑動</strong>瀏覽縮圖，點選 1-3 張作為關鍵幀：</div>
              <div class="thumbs-gallery">
                <button class="scroll-btn left" onclick="AIRender.scrollThumbs(-1)" title="向左">‹</button>
                <div id="thumbs" class="thumbs-scroll"></div>
                <button class="scroll-btn right" onclick="AIRender.scrollThumbs(1)" title="向右">›</button>
              </div>
              <div class="gallery-hint" id="gallery-hint"></div>
            </div>
          </div>

          <!-- Stage 2 -->
          <div id="stage2" class="stage">
            <h3><span class="stage-num">2</span>選擇關鍵幀並 AI 渲染</h3>
            <div class="hint">點擊上方預覽圖選 1-3 個時間點。AI 會把這些時間點重繪成寫實風格作為「外觀參考」。</div>

            <label for="kf-preset">風格預設</label>
            <select id="kf-preset" onchange="AIRender.onPresetChange()"></select>

            <label for="kf-prompt">Prompt</label>
            <textarea id="kf-prompt" rows="3"></textarea>

            <div id="selected-times" class="hint" style="margin-top:6px">已選時間：（無）</div>

            <button id="render-kf-btn" class="full" onclick="AIRender.onRenderKeyframes()" disabled>渲染關鍵幀</button>

            <div id="stage2-status" class="status" style="display:none"></div>
            <div class="progress" id="kf-progress" style="display:none"><div id="kf-progress-bar" class="progress-bar"></div></div>

            <div id="keyframe-result" class="keyframe-result" style="display:none"></div>
          </div>

          <!-- Stage 3 -->
          <div id="stage3" class="stage">
            <h3><span class="stage-num">3</span>生成最終影片</h3>
            <div class="hint">把結構影片 + 寫實關鍵幀餵給 Seedance 2.0，生成保留你的運鏡、外觀寫實的影片。</div>

            <label for="extra-prompt">額外風格提示（可選）</label>
            <textarea id="extra-prompt" rows="2" placeholder="例如：cinematic, dramatic lighting, dust particles in air"></textarea>

            <div class="row">
              <div>
                <label for="duration">時長</label>
                <select id="duration">
                  <option value="auto">auto（推薦）</option>
                  <option value="5">5 秒</option>
                  <option value="8">8 秒</option>
                  <option value="10">10 秒</option>
                  <option value="15">15 秒（最長）</option>
                </select>
              </div>
              <div>
                <label for="aspect">比例</label>
                <select id="aspect">
                  <option value="16:9">16:9</option>
                  <option value="9:16">9:16</option>
                  <option value="1:1">1:1</option>
                  <option value="21:9">21:9</option>
                </select>
              </div>
            </div>

            <button id="gen-final-btn" class="full" onclick="AIRender.onGenerateFinal()" disabled>生成最終影片</button>

            <div id="stage3-status" class="status" style="display:none"></div>

            <div id="final-result" style="display:none">
              <video id="final-video" controls></video>
              <div id="final-link" class="file-link"></div>
            </div>
          </div>

          <script>
            window.AIRender = {
              presets: {},
              selectedTimes: [],
              maxKeyframes: 3,
              structureReady: false,
              keyframesReady: false,

              init: function(d) {
                this.presets = d.presets;
                var sel = document.getElementById('kf-preset');
                sel.innerHTML = '';
                Object.keys(this.presets).forEach(function(k) {
                  var o = document.createElement('option');
                  o.value = k; o.textContent = AIRender.presets[k].name;
                  sel.appendChild(o);
                });
                sel.value = d.style_preset || Object.keys(this.presets)[0];
                document.getElementById('kf-prompt').value = d.last_prompt || '';
              },

              onPresetChange: function() {
                var k = document.getElementById('kf-preset').value;
                if (this.presets[k]) document.getElementById('kf-prompt').value = this.presets[k].prompt;
              },

              // 從歷史載入：跳過已經完成的階段，直接顯示對應的 UI 狀態
              loadFromHistory: function(p) {
                // 標記 Stage 1 為完成狀態
                this.structureReady = true;
                document.getElementById('stage1').classList.add('done');
                document.getElementById('stage1').classList.remove('active');
                this.setStage1Status('✓ 已從歷史載入結構影片（時長 ' + p.duration + 's）', 'success');

                // 隱藏錄製控制（避免使用者誤錄一段新的覆蓋掉）
                document.getElementById('start-rec-btn').textContent = '● 重新錄製（會覆蓋目前載入的內容）';

                // 顯示縮圖 gallery
                if (p.thumbs && p.thumbs.length) {
                  document.getElementById('rec-duration').textContent = p.duration;
                  document.getElementById('structure-preview').style.display = 'block';
                  var thumbs = document.getElementById('thumbs');
                  thumbs.innerHTML = '';
                  p.thumbs.forEach(function(t, i) {
                    var d = document.createElement('div');
                    d.className = 'thumb';
                    d.dataset.time = t.time;
                    d.onclick = function() { AIRender.toggleThumb(d, t.time); };
                    d.ondblclick = function(ev) {
                      ev.stopPropagation();
                      AIRender.openLightbox(t.data_url, '時間 ' + t.time.toFixed(1) + 's');
                    };
                    d.innerHTML =
                      '<img src="' + t.data_url + '">' +
                      '<div class="thumb-time">' + t.time.toFixed(1) + 's</div>' +
                      '<div class="thumb-badge"></div>';
                    thumbs.appendChild(d);
                  });
                  document.getElementById('gallery-hint').textContent = '已載入 ' + p.thumbs.length + ' 張縮圖（單擊選取，雙擊放大預覽）';
                }

                // 還原 prompt
                if (p.prompt) document.getElementById('kf-prompt').value = p.prompt;
                if (p.extra_prompt) document.getElementById('extra-prompt').value = p.extra_prompt;

                // 如果有關鍵幀，標記 Stage 2 為完成、跳到 Stage 3
                if (p.has_keyframes && p.keyframes && p.keyframes.length) {
                  this.keyframesReady = true;
                  document.getElementById('stage2').classList.add('done');
                  document.getElementById('stage2').classList.remove('active');
                  document.getElementById('stage3').classList.add('active');
                  this.setStage2Status('✓ 已從歷史載入 ' + p.keyframes.length + ' 張關鍵幀（點圖可放大）', 'success');

                  var c = document.getElementById('keyframe-result');
                  c.innerHTML = '';
                  c.style.display = 'grid';
                  p.keyframes.forEach(function(k, i) {
                    var item = document.createElement('div');
                    item.className = 'kf-item';
                    item.innerHTML =
                      '<img src="' + k.data_url + '">' +
                      '<div class="kf-zoom-icon">🔍 點擊放大</div>';
                    item.onclick = function() {
                      AIRender.openLightbox(k.data_url, '關鍵幀 ' + (i + 1));
                    };
                    c.appendChild(item);
                  });

                  // 標記原本選的時間（用 badge 顯示）
                  if (p.keyframe_times) {
                    this.selectedTimes = p.keyframe_times.slice();
                    var times = this.selectedTimes;
                    document.querySelectorAll('#thumbs .thumb').forEach(function(el) {
                      var elTime = parseFloat(el.dataset.time);
                      // 找最接近的時間（容忍 0.5s 誤差）
                      var matched = times.findIndex(function(tt) { return Math.abs(tt - elTime) < 0.5; });
                      if (matched >= 0) {
                        el.classList.add('selected');
                      }
                    });
                    AIRender.refreshBadges();
                    document.getElementById('selected-times').textContent = '已選時間：' +
                      times.map(function(t) { return t.toFixed(1) + 's'; }).join(', ');
                  }

                  document.getElementById('gen-final-btn').disabled = false;
                } else {
                  // 沒關鍵幀：跳到 Stage 2
                  document.getElementById('stage2').classList.add('active');
                }
              },

              setStageStatus: function(stageId, msg, cls) {
                var e = document.getElementById(stageId);
                if (!e) return;
                e.style.display = 'block';
                e.className = 'status' + (cls === 'error' ? ' error' : cls === 'success' ? ' success' : '');
                if (cls === 'spinner') {
                  e.innerHTML = '<span class="spinner"></span>' + msg;
                } else {
                  e.textContent = msg;
                }
              },

              setStage1Status: function(m, c) { this.setStageStatus('stage1-status', m, c); },
              setStage2Status: function(m, c) { this.setStageStatus('stage2-status', m, c); },
              setStage3Status: function(m, c) { this.setStageStatus('stage3-status', m, c); },

              setError: function(msg) {
                var target = this.keyframesReady ? 'stage3-status' : (this.structureReady ? 'stage2-status' : 'stage1-status');
                this.setStageStatus(target, '錯誤：' + msg, 'error');
                document.getElementById('start-rec-btn').style.display = 'block';
                document.getElementById('recording-info').style.display = 'none';
                document.getElementById('render-kf-btn').disabled = !this.structureReady || this.selectedTimes.length === 0;
                document.getElementById('gen-final-btn').disabled = !this.keyframesReady;
              },

              // Stage 1
              onStartRec: function() {
                document.getElementById('start-rec-btn').style.display = 'none';
                document.getElementById('recording-info').style.display = 'flex';
                document.getElementById('structure-preview').style.display = 'none';
                document.getElementById('stage1-status').style.display = 'none';
                sketchup.on_start_recording();
              },
              onRecordingStarted: function() {
                document.getElementById('rec-elapsed').textContent = '0.0s';
                document.getElementById('rec-count').textContent = '0';
              },
              onRecordingTick: function(p) {
                document.getElementById('rec-elapsed').textContent = p.elapsed.toFixed(1) + 's';
                document.getElementById('rec-count').textContent = p.count;
              },
              onStopRec: function() {
                document.getElementById('recording-info').style.display = 'none';
                document.getElementById('start-rec-btn').style.display = 'block';
                this.setStage1Status('處理中...', 'spinner');
                sketchup.on_stop_recording();
              },

              onStructureReady: function(p) {
                this.structureReady = true;
                document.getElementById('stage1').classList.add('done');
                document.getElementById('stage1').classList.remove('active');
                document.getElementById('stage2').classList.add('active');
                this.setStage1Status('✓ 結構影片完成（' + p.duration + 's，' + p.thumbs.length + ' 張縮圖）', 'success');

                document.getElementById('rec-duration').textContent = p.duration;
                document.getElementById('structure-preview').style.display = 'block';
                // appendThumb 已經把縮圖一張張加進去了，這裡不再 reset
                this.updateGalleryHint();
              },

              // 漸進式加入縮圖（Ruby 端在擷取每張時就推一次，UI 比較有動態感）
              appendThumb: function(p) {
                var thumbs = document.getElementById('thumbs');
                // 第一張時清空容器（避免重新錄製時殘留舊縮圖）
                if (p.index === 0) {
                  thumbs.innerHTML = '';
                  this.selectedTimes = [];
                  document.getElementById('selected-times').textContent = '已選時間：（無）';
                  document.getElementById('render-kf-btn').disabled = true;
                }
                var t = p.thumb;
                var d = document.createElement('div');
                d.className = 'thumb';
                d.dataset.time = t.time;
                d.onclick = function(ev) {
                  // shift+click 或單擊空白處放大；點到圖以外的小區域當選取
                  AIRender.toggleThumb(d, t.time);
                };
                // 雙擊放大預覽
                d.ondblclick = function(ev) {
                  ev.stopPropagation();
                  AIRender.openLightbox(t.data_url, '時間 ' + t.time.toFixed(1) + 's');
                };
                d.innerHTML =
                  '<img src="' + t.data_url + '">' +
                  '<div class="thumb-time">' + t.time.toFixed(1) + 's</div>' +
                  '<div class="thumb-badge"></div>';
                thumbs.appendChild(d);
                document.getElementById('gallery-hint').textContent =
                  '已載入 ' + (p.index + 1) + ' / ' + p.total + ' 張縮圖（單擊選取，雙擊放大預覽）';
              },

              scrollThumbs: function(direction) {
                var el = document.getElementById('thumbs');
                el.scrollBy({ left: direction * 300, behavior: 'smooth' });
              },

              updateGalleryHint: function() {
                var hint = document.getElementById('gallery-hint');
                if (this.selectedTimes.length > 0) {
                  hint.textContent = '已選 ' + this.selectedTimes.length + ' / ' + this.maxKeyframes + ' 張關鍵幀（單擊取消選取，雙擊放大預覽）';
                } else {
                  hint.textContent = '單擊縮圖選取作為關鍵幀，雙擊放大預覽';
                }
              },

              toggleThumb: function(el, time) {
                if (el.classList.contains('selected')) {
                  el.classList.remove('selected');
                  this.selectedTimes = this.selectedTimes.filter(function(t) { return t !== time; });
                } else {
                  if (this.selectedTimes.length >= this.maxKeyframes) {
                    alert('最多選 ' + this.maxKeyframes + ' 個關鍵幀');
                    return;
                  }
                  el.classList.add('selected');
                  this.selectedTimes.push(time);
                  this.selectedTimes.sort(function(a, b) { return a - b; });
                }
                // 更新所有縮圖的編號 badge
                this.refreshBadges();
                document.getElementById('selected-times').textContent = '已選時間：' +
                  (this.selectedTimes.length ? this.selectedTimes.map(function(t) { return t.toFixed(1) + 's'; }).join(', ') : '（無）');
                document.getElementById('render-kf-btn').disabled = (this.selectedTimes.length === 0);
                this.updateGalleryHint();
              },

              refreshBadges: function() {
                var self = this;
                document.querySelectorAll('#thumbs .thumb').forEach(function(el) {
                  var t = parseFloat(el.dataset.time);
                  var idx = self.selectedTimes.indexOf(t);
                  var badge = el.querySelector('.thumb-badge');
                  if (badge) badge.textContent = idx >= 0 ? (idx + 1) : '';
                });
              },

              // Lightbox：點圖放大
              openLightbox: function(dataUrl, caption) {
                var lb = document.getElementById('lightbox');
                var img = document.getElementById('lightbox-img');
                var cap = document.getElementById('lightbox-caption');
                img.src = dataUrl;
                cap.textContent = caption || '';
                lb.classList.add('show');
              },
              closeLightbox: function() {
                document.getElementById('lightbox').classList.remove('show');
              },

              // Stage 2
              onRenderKeyframes: function() {
                var p = document.getElementById('kf-prompt').value.trim();
                if (!p) { alert('請輸入 prompt'); return; }
                if (this.selectedTimes.length === 0) { alert('請至少選一個關鍵幀'); return; }

                document.getElementById('render-kf-btn').disabled = true;
                document.getElementById('keyframe-result').style.display = 'none';
                document.getElementById('kf-progress').style.display = 'block';
                document.getElementById('kf-progress-bar').style.width = '0%';
                this.setStage2Status('準備中...', 'spinner');

                sketchup.on_render_keyframes(JSON.stringify(this.selectedTimes), p);
              },

              onKeyframeProgress: function(p) {
                this.setStage2Status(p.message, 'spinner');
                var pct = (p.current / p.total * 100).toFixed(0);
                document.getElementById('kf-progress-bar').style.width = pct + '%';
              },

              onKeyframesReady: function(p) {
                this.keyframesReady = true;
                document.getElementById('stage2').classList.add('done');
                document.getElementById('stage2').classList.remove('active');
                document.getElementById('stage3').classList.add('active');

                var failures = p.failures || [];
                var statusMsg, statusType;
                if (failures.length === 0) {
                  statusMsg = '✓ 關鍵幀渲染完成（' + p.keyframes.length + ' 張，點圖可放大）';
                  statusType = 'success';
                } else {
                  statusMsg = '⚠ 部分完成：' + p.keyframes.length + ' 張成功、' +
                              failures.length + ' 張失敗（OpenAI 伺服器繁忙）。可繼續或重新渲染失敗那幾張。';
                  statusType = 'error';
                }
                this.setStage2Status(statusMsg, statusType);
                document.getElementById('kf-progress').style.display = 'none';

                var c = document.getElementById('keyframe-result');
                c.innerHTML = '';
                c.style.display = 'grid';
                p.keyframes.forEach(function(k, i) {
                  var item = document.createElement('div');
                  item.className = 'kf-item';
                  item.innerHTML =
                    '<img src="' + k.data_url + '">' +
                    '<div class="kf-zoom-icon">🔍 點擊放大</div>';
                  item.onclick = function() {
                    AIRender.openLightbox(k.data_url, '關鍵幀 ' + (i + 1));
                  };
                  c.appendChild(item);
                });

                // 至少有一張成功才能進 Stage 3
                document.getElementById('gen-final-btn').disabled = (p.keyframes.length === 0);
                // 允許在這裡重新渲染（再選別的時間點或同樣時間點重試）
                document.getElementById('render-kf-btn').disabled = (this.selectedTimes.length === 0);
              },

              // Stage 3
              onGenerateFinal: function() {
                var ep = document.getElementById('extra-prompt').value.trim();
                var dur = document.getElementById('duration').value;
                var asp = document.getElementById('aspect').value;
                document.getElementById('gen-final-btn').disabled = true;
                document.getElementById('final-result').style.display = 'none';
                this.setStage3Status('提交任務中...', 'spinner');
                sketchup.on_generate_final(ep, '720p', dur, asp);
              },

              onFinalReady: function(p) {
                document.getElementById('stage3').classList.add('done');
                document.getElementById('stage3').classList.remove('active');
                this.setStage3Status('✓ 最終影片完成！', 'success');

                var v = document.getElementById('final-video');
                v.src = 'file://' + p.file_path;
                document.getElementById('final-result').style.display = 'block';

                var l = document.getElementById('final-link');
                l.textContent = '在檔案總管中顯示：' + p.file_path;
                l.onclick = function() { sketchup.on_show_file(p.file_path); };

                document.getElementById('gen-final-btn').disabled = false;
              }
            };

            window.addEventListener('load', function() { sketchup.on_loaded(); });

            // ESC 關閉 lightbox
            document.addEventListener('keydown', function(ev) {
              if (ev.key === 'Escape') AIRender.closeLightbox();
            });
          </script>

          <!-- Lightbox 大圖預覽 -->
          <div id="lightbox" class="lightbox" onclick="AIRender.closeLightbox()">
            <span class="lightbox-close" onclick="event.stopPropagation();AIRender.closeLightbox()">×</span>
            <img id="lightbox-img" src="" onclick="event.stopPropagation()">
            <div id="lightbox-caption" class="lightbox-caption"></div>
          </div>
        </body></html>
      HTML
    end

    # ============================================================
    # HTML：歷史紀錄對話框
    # ============================================================

    def self.history_dialog_html
      <<~'HTML'
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>
          *{box-sizing:border-box}
          body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:16px;background:#f5f5f7;color:#1d1d1f;font-size:13px}
          h2{margin:0 0 4px 0;font-size:16px}
          .subtitle{color:#6e6e73;margin-bottom:12px;font-size:11px;display:flex;justify-content:space-between;align-items:center}
          .refresh-btn{background:#e8e8ed;border:none;border-radius:5px;padding:4px 10px;font-size:11px;cursor:pointer;color:#1d1d1f}
          .refresh-btn:hover{background:#d8d8dd}
          .empty{padding:40px 20px;text-align:center;color:#86868b;background:white;border-radius:8px;border:1px dashed #d2d2d7}
          .task{background:white;border:1px solid #d2d2d7;border-radius:8px;padding:12px;margin-bottom:10px;display:flex;gap:12px}
          .task.failed{border-color:#ffb4ad;background:#fff7f6}
          .task.completed{border-color:#c8e6c9}
          .task.fal_in_progress,.task.submitting{border-color:#ffd699;background:#fffbf2}
          .task-thumb{flex:0 0 120px;height:68px;border-radius:5px;overflow:hidden;background:#000;position:relative;cursor:pointer}
          .task-thumb img{width:100%;height:100%;object-fit:cover}
          .task-thumb-empty{display:flex;align-items:center;justify-content:center;height:100%;color:#666;font-size:11px;background:#1d1d1f;color:#999}
          .task-info{flex:1;min-width:0}
          .task-header{display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:4px}
          .task-time{font-size:10px;color:#86868b;font-variant-numeric:tabular-nums}
          .task-stage{display:inline-block;padding:2px 8px;border-radius:10px;font-size:10px;font-weight:600;text-transform:uppercase;letter-spacing:0.3px}
          .task-stage.completed{background:#d1f4d1;color:#1a7d3a}
          .task-stage.failed{background:#ffd6d3;color:#c00}
          .task-stage.keyframes_done,.task-stage.keyframes_partial{background:#cfe5ff;color:#0040a0}
          .task-stage.structure_done{background:#fff0c2;color:#7a5500}
          .task-stage.fal_in_progress,.task-stage.submitting{background:#ffe1b3;color:#8a4500}
          .task-stage.recording{background:#e8e8ed;color:#666}
          .task-prompt{font-size:11px;color:#3a3a3c;line-height:1.4;max-height:32px;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;margin-bottom:6px}
          .task-meta{font-size:10px;color:#86868b;margin-bottom:8px;font-variant-numeric:tabular-nums}
          .task-actions{display:flex;gap:6px;flex-wrap:wrap}
          .task-actions button{padding:4px 10px;font-size:11px;border:none;border-radius:4px;cursor:pointer;font-weight:600;margin:0}
          .btn-primary{background:#007aff;color:white}
          .btn-primary:hover{background:#0051d5}
          .btn-resume{background:#ff9500;color:white}
          .btn-resume:hover{background:#cc7700}
          .btn-secondary{background:#e8e8ed;color:#1d1d1f}
          .btn-secondary:hover{background:#d8d8dd}
          .btn-danger{background:transparent;color:#ff3b30;border:1px solid #ffd0cd!important}
          .btn-danger:hover{background:#ffe8e8}
          .resume-status{margin-top:6px;padding:4px 8px;background:#fff5e6;border-radius:4px;font-size:11px;color:#7a4500;display:none}
          .resume-status.error{background:#ffe8e8;color:#c00}
          .keyframe-strip{display:flex;gap:4px;margin-top:6px}
          .keyframe-strip img{width:48px;height:32px;object-fit:cover;border-radius:3px;border:1px solid #d2d2d7;cursor:pointer}
          .summary{padding:8px 12px;background:#e8e8ed;border-radius:6px;font-size:11px;color:#3a3a3c;margin-bottom:12px;display:flex;justify-content:space-between}
          /* Lightbox */
          .lightbox{position:fixed;top:0;left:0;right:0;bottom:0;background:rgba(0,0,0,0.92);z-index:9999;display:none;align-items:center;justify-content:center;cursor:zoom-out;padding:24px}
          .lightbox.show{display:flex}
          .lightbox img{max-width:100%;max-height:100%;border-radius:6px}
          .lightbox-close{position:absolute;top:16px;right:20px;color:white;font-size:28px;cursor:pointer;line-height:1;width:36px;height:36px;display:flex;align-items:center;justify-content:center;border-radius:50%;background:rgba(255,255,255,0.1)}
          video.preview{width:100%;max-width:560px;border-radius:6px;background:#000}
        </style></head>
        <body>
          <h2>歷史紀錄</h2>
          <div class="subtitle">
            <span>每筆任務的中間產物都會被保留（最多 <span id="max-tasks">20</span> 筆）。</span>
            <button class="refresh-btn" onclick="sketchup.on_refresh()">⟳ 重新整理</button>
          </div>

          <div id="summary" class="summary" style="display:none">
            <span><strong id="task-count">0</strong> 筆任務</span>
            <span>磁碟使用：<strong id="total-size">0 B</strong></span>
          </div>

          <div id="list"></div>

          <div id="lightbox" class="lightbox" onclick="AIRender.closeLightbox()">
            <span class="lightbox-close" onclick="event.stopPropagation();AIRender.closeLightbox()">×</span>
            <img id="lightbox-img" src="" onclick="event.stopPropagation()">
          </div>

          <script>
            window.AIRender = {
              renderList: function(p) {
                document.getElementById('max-tasks').textContent = p.max_tasks;

                var list = document.getElementById('list');
                if (!p.tasks.length) {
                  list.innerHTML = '<div class="empty">還沒有歷史紀錄。<br><br>製作一支環繞影片後就會出現在這裡。</div>';
                  document.getElementById('summary').style.display = 'none';
                  return;
                }

                document.getElementById('summary').style.display = 'flex';
                document.getElementById('task-count').textContent = p.tasks.length;
                document.getElementById('total-size').textContent = p.total_size;

                list.innerHTML = '';
                p.tasks.forEach(function(t) {
                  list.appendChild(AIRender.renderTask(t));
                });
              },

              renderTask: function(t) {
                var el = document.createElement('div');
                el.className = 'task ' + (t.stage || '');
                el.id = 'task-' + t.id;

                var time = new Date(t.created_at * 1000);
                var timeStr = time.toLocaleString('zh-TW', { dateStyle: 'short', timeStyle: 'short' });

                var stageLabel = AIRender.stageLabel(t.stage);

                // Thumb（優先用 final 影片的縮圖，沒有則用第一張關鍵幀，再沒有則用結構影片）
                var thumbHtml;
                if (t.thumb_url) {
                  thumbHtml = '<img src="' + t.thumb_url + '" alt="">';
                } else {
                  thumbHtml = '<div class="task-thumb-empty">無預覽</div>';
                }

                // 構造 actions
                var actions = [];
                if (t.has_final && t.final_path) {
                  actions.push('<button class="btn-primary" onclick="AIRender.preview(\'' + t.final_path.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + '\', true)">▶ 看影片</button>');
                  actions.push('<button class="btn-secondary" onclick="sketchup.on_show_file(' + JSON.stringify(t.final_path) + ')">在檔案總管</button>');
                }
                if (t.fal_request_id && !t.has_final) {
                  actions.push('<button class="btn-resume" onclick="sketchup.on_resume(\'' + t.id + '\')">↻ 續傳</button>');
                }
                if (t.has_keyframes) {
                  actions.push('<button class="btn-secondary" onclick="sketchup.on_load_keyframes(\'' + t.id + '\')">載入關鍵幀</button>');
                }
                if (t.has_structure && !t.has_keyframes) {
                  actions.push('<button class="btn-secondary" onclick="sketchup.on_load_structure(\'' + t.id + '\')">載入結構影片</button>');
                }
                actions.push('<button class="btn-danger" onclick="AIRender.confirmDelete(\'' + t.id + '\')">刪除</button>');

                // 關鍵幀預覽 strip
                var kfStrip = '';
                if (t.keyframe_urls && t.keyframe_urls.length) {
                  kfStrip = '<div class="keyframe-strip">';
                  t.keyframe_urls.forEach(function(url, i) {
                    kfStrip += '<img src="' + url + '" onclick="AIRender.openLightbox(\'' + url + '\')" title="關鍵幀 ' + (i + 1) + '">';
                  });
                  kfStrip += '</div>';
                }

                // Meta info
                var metaParts = [];
                if (t.duration) metaParts.push('時長 ' + t.duration.toFixed(1) + 's');
                if (t.resolution) metaParts.push(t.resolution);
                if (t.aspect_ratio) metaParts.push(t.aspect_ratio);
                if (t.fal_request_id) metaParts.push('fal: ' + t.fal_request_id.substr(0, 8));

                var promptHtml = t.prompt ? '<div class="task-prompt" title="' + AIRender.escapeAttr(t.prompt) + '">' + AIRender.escapeHtml(t.prompt) + '</div>' : '';
                var errorHtml = t.error ? '<div class="task-prompt" style="color:#c00" title="' + AIRender.escapeAttr(t.error) + '">⚠ ' + AIRender.escapeHtml(t.error.substring(0, 200)) + '</div>' : '';

                el.innerHTML =
                  '<div class="task-thumb" ' + (t.thumb_url ? 'onclick="AIRender.openLightbox(\'' + t.thumb_url + '\')"' : '') + '>' + thumbHtml + '</div>' +
                  '<div class="task-info">' +
                    '<div class="task-header">' +
                      '<span class="task-stage ' + t.stage + '">' + stageLabel + '</span>' +
                      '<span class="task-time">' + timeStr + '</span>' +
                    '</div>' +
                    promptHtml +
                    errorHtml +
                    '<div class="task-meta">' + metaParts.join(' · ') + '</div>' +
                    '<div class="task-actions">' + actions.join('') + '</div>' +
                    '<div class="resume-status" id="resume-' + t.id + '"></div>' +
                    kfStrip +
                  '</div>';
                return el;
              },

              stageLabel: function(stage) {
                return {
                  'recording': '錄製中',
                  'structure_done': '結構完成',
                  'keyframes_partial': '關鍵幀進行中',
                  'keyframes_done': '關鍵幀完成',
                  'submitting': 'fal 提交中',
                  'fal_in_progress': 'fal 處理中',
                  'completed': '✓ 已完成',
                  'failed': '✗ 失敗'
                }[stage] || stage;
              },

              setResumeStatus: function(taskId, msg, isError) {
                var el = document.getElementById('resume-' + taskId);
                if (!el) return;
                el.style.display = 'block';
                el.className = 'resume-status' + (isError ? ' error' : '');
                el.textContent = msg;
              },

              confirmDelete: function(taskId) {
                if (confirm('確定刪除這筆任務？檔案會永久刪除無法還原。')) {
                  sketchup.on_delete(taskId);
                }
              },

              preview: function(path, isVideo) {
                if (isVideo) {
                  // 影片用單獨的 lightbox 開
                  var lb = document.getElementById('lightbox');
                  var img = document.getElementById('lightbox-img');
                  img.style.display = 'none';
                  // 移除舊 video
                  var oldVid = lb.querySelector('video');
                  if (oldVid) oldVid.remove();
                  var v = document.createElement('video');
                  v.controls = true;
                  v.autoplay = true;
                  v.className = 'preview';
                  v.src = 'file://' + path;
                  v.onclick = function(e) { e.stopPropagation(); };
                  lb.appendChild(v);
                  lb.classList.add('show');
                } else {
                  AIRender.openLightbox(path);
                }
              },

              openLightbox: function(dataUrl) {
                var lb = document.getElementById('lightbox');
                var img = document.getElementById('lightbox-img');
                img.style.display = 'block';
                img.src = dataUrl;
                var oldVid = lb.querySelector('video');
                if (oldVid) oldVid.remove();
                lb.classList.add('show');
              },

              closeLightbox: function() {
                var lb = document.getElementById('lightbox');
                lb.classList.remove('show');
                var v = lb.querySelector('video');
                if (v) { v.pause(); v.remove(); }
              },

              refresh: function() { sketchup.on_refresh(); },

              escapeHtml: function(s) {
                return String(s).replace(/[&<>]/g, function(c) {
                  return { '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c];
                });
              },
              escapeAttr: function(s) {
                return String(s).replace(/"/g, '&quot;').replace(/[&<>]/g, function(c) {
                  return { '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c];
                });
              }
            };

            document.addEventListener('keydown', function(ev) {
              if (ev.key === 'Escape') AIRender.closeLightbox();
            });

            window.addEventListener('load', function() { sketchup.on_loaded(); });
          </script>
        </body></html>
      HTML
    end

  end
end
