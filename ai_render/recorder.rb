# ai_render/recorder.rb
# 運鏡錄製模組
#
# 設計理由：SketchUp Ruby 的 view.write_image 太慢無法即時錄影。
# 改用「取樣相機狀態 → 事後重播逐幀截圖」的兩階段做法。

module AIRender
  module Recorder

    @recording   = false
    @samples     = []   # 相機狀態樣本陣列
    @start_time  = nil
    @timer_id    = nil
    @on_update   = nil  # callback(elapsed_seconds, sample_count)

    def self.recording?
      @recording
    end

    # 開始錄製。on_update 是回呼，UI 可顯示經過時間與樣本數。
    def self.start(on_update: nil)
      raise "已經在錄製中" if @recording

      @samples    = []
      @start_time = Time.now
      @on_update  = on_update
      @recording  = true

      interval_ms  = Settings.get('video_record_interval_ms').to_i
      interval_sec = interval_ms / 1000.0

      # 立刻取第一張
      sample_now

      # 開定時器
      @timer_id = UI.start_timer(interval_sec, true) do
        if @recording
          begin
            sample_now
          rescue => e
            puts "AIRender Recorder error: #{e.message}"
          end
        end
      end
    end

    def self.stop
      return unless @recording

      @recording = false
      if @timer_id
        UI.stop_timer(@timer_id)
        @timer_id = nil
      end

      sample_now  # 收尾再取一張
      @samples
    end

    def self.sample_count
      @samples.length
    end

    def self.elapsed
      return 0.0 unless @start_time
      Time.now - @start_time
    end

    # 取一個相機狀態樣本
    def self.sample_now
      view   = Sketchup.active_model.active_view
      camera = view.camera

      sample = {
        time:       Time.now - @start_time,
        eye:        camera.eye.to_a,
        target:     camera.target.to_a,
        up:         camera.up.to_a,
        perspective: camera.perspective?,
        fov:        camera.fov,
        aspect:     camera.aspect_ratio
      }
      @samples << sample

      @on_update&.call(elapsed, @samples.length)
    rescue => e
      puts "sample_now failed: #{e.message}"
    end

    # 取得錄製的樣本（外部讀取用）
    def self.samples
      @samples.dup
    end

    # ===========================================================
    # 重播階段：把樣本逐幀截圖，再用 ffmpeg 串成 mp4
    # ===========================================================
    #
    # output_fps:    要產出的影片幀率（24 標準）
    # width/height:  截圖解析度
    # on_progress:   回呼(current_frame, total_frames)
    # 回傳：產出的 mp4 路徑
    def self.render_to_video(output_fps: 24, width: 1280, height: 720, on_progress: nil)
      raise "尚未錄製或樣本不足" if @samples.length < 2

      total_duration = @samples.last[:time]
      total_frames   = (total_duration * output_fps).ceil

      # 暫存資料夾
      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      frames_dir = File.join(Capture.temp_dir, "structure_frames_#{timestamp}")
      Dir.mkdir(frames_dir) unless File.directory?(frames_dir)

      view   = Sketchup.active_model.active_view
      camera = view.camera

      # 備份原本的相機，結束後還原
      orig = backup_camera(camera)

      begin
        total_frames.times do |i|
          target_time = i.to_f / output_fps
          sample      = interpolate_sample(target_time)

          apply_sample_to_camera(camera, sample)
          view.invalidate

          frame_path = File.join(frames_dir, format('frame_%06d.png', i))
          view.write_image(
            filename:    frame_path,
            width:       width,
            height:      height,
            antialias:   true,
            compression: 0.9,
            transparent: false
          )

          on_progress&.call(i + 1, total_frames)
        end
      ensure
        restore_camera(camera, orig)
        view.invalidate
      end

      # 用 ffmpeg 串
      output_video = File.join(Capture.temp_dir, "structure_video_#{timestamp}.mp4")
      run_ffmpeg(frames_dir, output_video, output_fps)

      # 清理 frames（節省空間）
      cleanup_frames(frames_dir)

      output_video
    end

    # 依時間在樣本之間做線性插值
    def self.interpolate_sample(target_time)
      return @samples.first if target_time <= @samples.first[:time]
      return @samples.last  if target_time >= @samples.last[:time]

      # 找到目標時間落在哪兩個樣本之間
      idx = @samples.find_index { |s| s[:time] >= target_time }
      a = @samples[idx - 1]
      b = @samples[idx]

      span = b[:time] - a[:time]
      t    = span > 0 ? (target_time - a[:time]) / span : 0.0

      {
        time:        target_time,
        eye:         lerp_vec(a[:eye],    b[:eye],    t),
        target:      lerp_vec(a[:target], b[:target], t),
        up:          lerp_vec(a[:up],     b[:up],     t),
        perspective: a[:perspective],
        fov:         lerp(a[:fov],    b[:fov],    t),
        aspect:      lerp(a[:aspect], b[:aspect], t)
      }
    end

    def self.lerp(a, b, t)
      a + (b - a) * t
    end

    def self.lerp_vec(a, b, t)
      [lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)]
    end

    def self.apply_sample_to_camera(camera, sample)
      eye    = Geom::Point3d.new(sample[:eye])
      target = Geom::Point3d.new(sample[:target])
      up     = Geom::Vector3d.new(sample[:up])
      camera.set(eye, target, up)
      camera.perspective = sample[:perspective]
      if sample[:perspective]
        camera.fov = sample[:fov] if sample[:fov] && sample[:fov] > 0
      end
    end

    def self.backup_camera(camera)
      {
        eye:         camera.eye.to_a,
        target:      camera.target.to_a,
        up:          camera.up.to_a,
        perspective: camera.perspective?,
        fov:         camera.fov,
        aspect:      camera.aspect_ratio
      }
    end

    def self.restore_camera(camera, data)
      apply_sample_to_camera(camera, data)
    end

    # ===========================================================
    # ffmpeg 整合
    # ===========================================================

    def self.run_ffmpeg(frames_dir, output, fps)
      ffmpeg = ffmpeg_executable
      raise "找不到 ffmpeg。請至 https://ffmpeg.org 安裝後重試。" unless ffmpeg

      pattern = File.join(frames_dir, 'frame_%06d.png')

      # -y 覆蓋、-framerate 輸入幀率、libx264 編碼、-pix_fmt 確保播放器相容
      cmd = [
        quote_path(ffmpeg),
        '-y',
        '-framerate', fps.to_s,
        '-i', quote_path(pattern),
        '-c:v', 'libx264',
        '-pix_fmt', 'yuv420p',
        '-crf', '20',
        quote_path(output)
      ].join(' ')

      result = `#{cmd} 2>&1`
      unless $?.success? && File.exist?(output)
        raise "ffmpeg 執行失敗：\n#{result.lines.last(20).join}"
      end

      output
    end

    def self.ffmpeg_executable
      # 優先用設定指定的路徑
      configured = Settings.get('ffmpeg_path').to_s.strip
      return configured if !configured.empty? && File.exist?(configured)

      # 試 PATH 上的 ffmpeg
      candidates = if Sketchup.platform == :platform_win
                     ['ffmpeg.exe', 'ffmpeg']
                   else
                     ['/usr/local/bin/ffmpeg', '/opt/homebrew/bin/ffmpeg', '/usr/bin/ffmpeg', 'ffmpeg']
                   end

      candidates.each do |c|
        if File.exist?(c)
          return c
        else
          # 試呼叫看看（PATH 上有的話會成功）
          if system("#{c} -version > #{null_device} 2>&1")
            return c
          end
        end
      end
      nil
    end

    def self.null_device
      Sketchup.platform == :platform_win ? 'NUL' : '/dev/null'
    end

    def self.quote_path(path)
      if Sketchup.platform == :platform_win
        %Q("#{path}")
      else
        %Q('#{path}')
      end
    end

    def self.cleanup_frames(dir)
      Dir.glob(File.join(dir, '*.png')).each { |f| File.delete(f) rescue nil }
      Dir.rmdir(dir) rescue nil
    end

    # 從錄製的影片中擷取特定時間點的單張圖（給使用者選關鍵幀用）
    def self.extract_frame_at(video_path, time_seconds, output_path = nil)
      ffmpeg = ffmpeg_executable
      raise "找不到 ffmpeg" unless ffmpeg

      output_path ||= File.join(Capture.temp_dir, "keyframe_#{Time.now.to_i}_#{rand(10000)}.png")

      cmd = [
        quote_path(ffmpeg),
        '-y',
        '-ss', time_seconds.to_s,
        '-i', quote_path(video_path),
        '-frames:v', '1',
        '-q:v', '2',
        quote_path(output_path)
      ].join(' ')

      `#{cmd} 2>&1`
      raise "擷取關鍵幀失敗" unless File.exist?(output_path)
      output_path
    end

  end
end
