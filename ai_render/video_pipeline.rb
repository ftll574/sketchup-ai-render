# ai_render/video_pipeline.rb
# 影片生成主流程
#
# 三階段：
# Stage 1: 錄製運鏡 → 結構影片 mp4 → 寫入歷史
# Stage 2: 從結構影片選關鍵幀 → 用 OpenAI 渲染寫實風格 → 更新歷史
# Stage 3: 把結構影片 + 寫實關鍵幀 → 用 Seedance 生成最終影片 → 更新歷史
#
# 每階段完成都立刻寫入歷史，所以即使 Stage 3 失敗或視窗關閉，
# 之前花錢產生的內容都還在歷史紀錄中可以重用。

module AIRender
  module VideoPipeline

    # 全流程狀態
    @structure_video_path = nil  # Stage 1 產出
    @keyframe_paths       = []   # Stage 2 產出（寫實關鍵幀）
    @final_video_path     = nil  # Stage 3 產出
    @current_task_id      = nil  # 當前任務的歷史 ID

    def self.reset
      @structure_video_path = nil
      @keyframe_paths       = []
      @final_video_path     = nil
      @current_task_id      = nil
    end

    def self.structure_video_path; @structure_video_path; end
    def self.keyframe_paths;       @keyframe_paths;       end
    def self.final_video_path;     @final_video_path;     end
    def self.current_task_id;      @current_task_id;      end

    # ---- 從歷史載入：填入指定任務的中間產物 ----
    #
    # mode:
    #   :keyframes - 載入結構影片 + 關鍵幀（跳過 Stage 1, 2，直接做 Stage 3）
    #   :structure - 只載入結構影片（跳過 Stage 1，重做 Stage 2, 3）
    def self.load_from_history(task_id, mode: :keyframes)
      task = History.find(task_id)
      raise "找不到歷史任務 #{task_id}" unless task

      structure_path = task['structure_video'] ? History.file_path(task_id, task['structure_video']) : nil
      raise "歷史任務沒有結構影片" unless structure_path && File.exist?(structure_path)

      @structure_video_path = structure_path
      @current_task_id      = task_id  # 繼續用同一筆歷史

      if mode == :keyframes
        kfs = Array(task['keyframes']).map { |k| History.file_path(task_id, k) }.compact
        raise "歷史任務沒有關鍵幀" if kfs.empty?
        @keyframe_paths = kfs
      else
        @keyframe_paths = []
      end

      @final_video_path = nil
      task
    end

    # ---- Stage 1: 錄製運鏡 ----

    def self.start_recording(on_update: nil)
      Recorder.start(on_update: on_update)
    end

    def self.stop_recording
      Recorder.stop
    end

    def self.recording?
      Recorder.recording?
    end

    # 把錄製的樣本渲染成結構影片，並建立新歷史任務
    def self.build_structure_video(on_progress: nil)
      raise "尚未錄製" if Recorder.sample_count < 2

      fps = Settings.get('video_fps').to_i
      fps = 24 if fps <= 0

      tmp_path = Recorder.render_to_video(
        output_fps:  fps,
        width:       1280,
        height:      720,
        on_progress: on_progress
      )

      # 建立新歷史任務並把結構影片存進去
      duration = recorded_duration
      task = History.create_task(prompt: '', duration: duration)
      @current_task_id = task['id']

      stored_name = History.store_file(@current_task_id, tmp_path, 'structure.mp4')
      History.update_task(@current_task_id, {
        'stage'           => 'structure_done',
        'structure_video' => stored_name,
        'duration'        => duration
      })

      # 用歷史中的副本作為後續使用的路徑
      @structure_video_path = History.file_path(@current_task_id, stored_name) || tmp_path
      @structure_video_path
    end

    def self.recorded_duration
      samples = Recorder.samples
      return 0.0 if samples.length < 2
      samples.last[:time]
    end

    # ---- Stage 2: 渲染關鍵幀 ----

    # 回傳: { paths: [...], failures: [{ time:, error: }] }
    def self.render_keyframes(times:, prompt:, on_progress: nil)
      raise "尚未產生結構影片" unless @structure_video_path && File.exist?(@structure_video_path)

      @keyframe_paths = []
      stored_names    = []
      failures        = []

      times.each_with_index do |t, i|
        on_progress&.call(i + 1, times.length, "擷取關鍵幀 #{i + 1}/#{times.length}（時間 #{t.round(1)}s）")

        begin
          source_frame = Recorder.extract_frame_at(@structure_video_path, t)
          on_progress&.call(i + 1, times.length, "OpenAI 渲染關鍵幀 #{i + 1}/#{times.length}（30-60 秒）")

          rendered = APIClient.render(image_path: source_frame, prompt: prompt)

          # 立即存到歷史，避免之後失敗丟失
          dest_name = "keyframe_#{i + 1}.png"
          stored = History.store_file(@current_task_id, rendered, dest_name) if @current_task_id
          stored_names << (stored || dest_name) if @current_task_id

          # 後續使用歷史中的副本（避免 temp 被清掉）
          path_to_use = if @current_task_id && stored
                         History.file_path(@current_task_id, stored)
                       else
                         rendered
                       end
          @keyframe_paths << path_to_use

          # 每張完成都更新歷史，這樣中斷後也保留進度
          if @current_task_id
            History.update_task(@current_task_id, {
              'prompt'         => prompt,
              'keyframe_times' => times[0..i],
              'keyframes'      => stored_names.compact,
              'stage'          => 'keyframes_partial'
            })
          end
        rescue => e
          failures << { time: t, error: e.message }
          on_progress&.call(i + 1, times.length, "⚠ 第 #{i + 1} 張失敗，繼續下一張：#{e.message[0..80]}")
        end
      end

      if @keyframe_paths.empty?
        msgs = failures.map { |f| "  時間 #{f[:time].round(1)}s: #{f[:error][0..120]}" }.join("\n")
        if @current_task_id
          History.update_task(@current_task_id, {
            'stage' => 'failed',
            'error' => "Stage 2 全部失敗：\n#{msgs}"
          })
        end
        raise "所有關鍵幀都失敗：\n#{msgs}"
      end

      # 標記 Stage 2 完成
      if @current_task_id
        History.update_task(@current_task_id, { 'stage' => 'keyframes_done' })
      end

      { paths: @keyframe_paths.dup, failures: failures }
    end

    # ---- Stage 3: 生成最終影片 ----

    def self.generate_final_video(extra_prompt: '', resolution: nil, duration: 'auto', aspect_ratio: '16:9', on_status: nil)
      raise "尚未產生結構影片" unless @structure_video_path && File.exist?(@structure_video_path)
      raise "尚未渲染關鍵幀"   if @keyframe_paths.empty?

      resolution_val = resolution || Settings.get('video_resolution') || '720p'

      # 預先把任務參數存進歷史，這樣即使後續失敗，使用者重試時可以看見之前的設定
      if @current_task_id
        History.update_task(@current_task_id, {
          'extra_prompt' => extra_prompt,
          'resolution'   => resolution_val,
          'aspect_ratio' => aspect_ratio,
          'stage'        => 'submitting'
        })
      end

      # 攔截 fal 的 submit response，把 request_id 存進歷史
      # 這樣 fal 任務即使在伺服器端還沒完成，也能用 request_id 續傳
      result = FalClient.reference_to_video(
        prompt:       extra_prompt,
        image_paths:  @keyframe_paths,
        video_path:   @structure_video_path,
        resolution:   resolution_val,
        duration:     duration,
        aspect_ratio: aspect_ratio,
        on_status:    on_status,
        on_submitted: ->(submit_response) {
          # 任務已提交但尚未完成，立刻把 request_id 寫進歷史以備續傳
          if @current_task_id
            History.update_task(@current_task_id, {
              'fal_request_id'   => submit_response['request_id'],
              'fal_model'        => Settings.get('video_model'),
              'fal_status_url'   => submit_response['status_url'],
              'fal_response_url' => submit_response['response_url'],
              'stage'            => 'fal_in_progress'
            })
          end
        }
      )

      @final_video_path = result

      # 完成後存到歷史
      if @current_task_id
        stored_final = History.store_file(@current_task_id, @final_video_path, 'final.mp4')
        History.update_task(@current_task_id, {
          'stage'       => 'completed',
          'final_video' => stored_final
        })
      end

      @final_video_path
    end

    # ---- 續傳：用儲存的 fal request_id 拉回結果 ----
    #
    # 從歷史紀錄中找到一個有 fal_request_id 但還沒完成的任務，
    # 直接呼叫 fal 取結果（不重新提交，不重複付費）
    def self.resume_fal_task(task_id, on_status: nil)
      task = History.find(task_id)
      raise "找不到歷史任務" unless task

      request_id = task['fal_request_id']
      raise "此任務沒有 fal request_id 可續傳" unless request_id && !request_id.empty?

      model = task['fal_model'] || Settings.get('video_model')

      # 載入結構影片與關鍵幀路徑
      load_from_history(task_id, mode: :keyframes) rescue nil

      # 直接續傳
      result_path = FalClient.resume_job(
        request_id:   request_id,
        model:        model,
        status_url:   task['fal_status_url'],
        response_url: task['fal_response_url'],
        on_status:    on_status
      )

      @final_video_path = result_path
      stored_final = History.store_file(task_id, result_path, 'final.mp4')
      History.update_task(task_id, {
        'stage'       => 'completed',
        'final_video' => stored_final,
        'error'       => nil
      })

      result_path
    end

  end
end
