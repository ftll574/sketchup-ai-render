# ai_render/capture.rb
# 截圖模組：把目前的 SketchUp 視窗存成 PNG 檔
# 之後會把這張圖當作 OpenAI image edit API 的輸入

module AIRender
  module Capture

    # 截圖並儲存到暫存路徑，回傳檔案路徑
    # width / height 控制截圖解析度（送給 OpenAI 前不用太大，省 token）
    def self.capture_view(width: 1536, height: 1024)
      model = Sketchup.active_model
      view  = model.active_view

      # 用時間戳避免覆蓋
      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      tmp_dir   = temp_dir
      filename  = File.join(tmp_dir, "ai_render_capture_#{timestamp}.png")

      # 寫入圖片
      # antialias: true 讓邊緣平滑
      # transparent: false 我們要實心背景
      keys = {
        :filename       => filename,
        :width          => width,
        :height         => height,
        :antialias      => true,
        :compression    => 0.9,
        :transparent    => false
      }

      success = view.write_image(keys)

      unless success && File.exist?(filename)
        raise "SketchUp 截圖失敗，請確認視窗有顯示模型內容"
      end

      filename
    end

    # 取得暫存資料夾，跨平台
    def self.temp_dir
      dir = if Sketchup.platform == :platform_win
              ENV['TEMP'] || ENV['TMP'] || 'C:/Temp'
            else
              ENV['TMPDIR'] || '/tmp'
            end

      ai_dir = File.join(dir, 'ai_render')
      Dir.mkdir(ai_dir) unless File.directory?(ai_dir)
      ai_dir
    end

    # 渲染結果儲存路徑（包含時間戳）
    def self.result_path
      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      File.join(temp_dir, "ai_render_result_#{timestamp}.png")
    end

    # 清理舊的暫存檔（保留最近 20 個）
    def self.cleanup_old_files
      files = Dir.glob(File.join(temp_dir, '*.png')).sort_by { |f| File.mtime(f) }
      old   = files[0...-20]  # 除了最新 20 個以外都刪掉
      old&.each { |f| File.delete(f) rescue nil }
    end

  end
end
