# ai_render/history.rb
# 歷史紀錄管理
#
# 儲存結構：
#   <plugin_data_dir>/history/
#     index.json              全部任務索引
#     <task_id>/
#       structure.mp4         Stage 1 產物
#       keyframe_1.png        Stage 2 產物
#       keyframe_2.png
#       final.mp4             Stage 3 產物
#       thumb.png             首張縮圖（給歷史清單用）
#
# Task 物件結構：
# {
#   id: 'task_20260507_153012_abcd',
#   created_at: 1746634212,           # epoch
#   stage: 'completed' | 'keyframes_done' | 'structure_done' | 'failed',
#   prompt: 'photorealistic ...',
#   extra_prompt: '',
#   duration: 8.5,
#   keyframe_times: [0.5, 4.2, 7.8],
#   structure_video: 'structure.mp4', # 相對 task 資料夾
#   keyframes: ['keyframe_1.png', ...],
#   final_video: 'final.mp4',
#   fal_request_id: '019e0173-...',   # 用於續傳
#   fal_model: 'bytedance/...',
#   fal_status_url: '...',
#   fal_response_url: '...',
#   resolution: '720p',
#   aspect_ratio: '16:9',
#   error: nil
# }

require 'json'
require 'fileutils'
require 'securerandom'

module AIRender
  module History

    MAX_TASKS = 20

    # 取得歷史資料夾根目錄（在 SketchUp plugin data 下）
    def self.history_dir
      base = File.join(Capture.temp_dir, '..', 'history')
      base = File.expand_path(base)
      FileUtils.mkdir_p(base) unless File.directory?(base)
      base
    end

    def self.index_path
      File.join(history_dir, 'index.json')
    end

    # 讀取所有任務（最新在前）
    def self.all_tasks
      return [] unless File.exist?(index_path)
      data = JSON.parse(File.read(index_path)) rescue []
      Array(data).sort_by { |t| -(t['created_at'] || 0) }
    rescue
      []
    end

    def self.find(task_id)
      all_tasks.find { |t| t['id'] == task_id }
    end

    # 寫入 index.json（覆寫整個檔案）
    def self.save_index(tasks)
      File.write(index_path, JSON.pretty_generate(tasks))
    rescue => e
      puts "AIRender History: 寫入索引失敗 #{e.message}"
    end

    # 建立新任務（只寫 metadata，檔案稍後加入）
    def self.create_task(prompt:, duration:)
      task_id = "task_#{Time.now.strftime('%Y%m%d_%H%M%S')}_#{SecureRandom.hex(2)}"
      task_dir = File.join(history_dir, task_id)
      FileUtils.mkdir_p(task_dir)

      task = {
        'id'              => task_id,
        'created_at'      => Time.now.to_i,
        'stage'           => 'recording',
        'prompt'          => prompt.to_s,
        'extra_prompt'    => '',
        'duration'        => duration.to_f,
        'keyframe_times'  => [],
        'structure_video' => nil,
        'keyframes'       => [],
        'final_video'     => nil,
        'fal_request_id'  => nil,
        'fal_model'       => nil,
        'fal_status_url'  => nil,
        'fal_response_url' => nil,
        'resolution'      => nil,
        'aspect_ratio'    => nil,
        'error'           => nil
      }

      tasks = all_tasks
      tasks.unshift(task)
      enforce_limit!(tasks)
      save_index(tasks)
      task
    end

    # 取得任務的檔案資料夾
    def self.task_dir(task_id)
      File.join(history_dir, task_id)
    end

    # 把檔案複製進任務資料夾，回傳相對路徑
    def self.store_file(task_id, src_path, dest_name)
      return nil unless src_path && File.exist?(src_path)
      dir = task_dir(task_id)
      FileUtils.mkdir_p(dir)
      dest_full = File.join(dir, dest_name)
      FileUtils.cp(src_path, dest_full)
      dest_name
    rescue => e
      puts "AIRender History: 儲存檔案失敗 #{e.message}"
      nil
    end

    # 取得任務內某檔案的完整路徑
    def self.file_path(task_id, relative_name)
      return nil unless relative_name
      full = File.join(task_dir(task_id), relative_name)
      File.exist?(full) ? full : nil
    end

    # 更新任務（merge 部分欄位）
    def self.update_task(task_id, updates)
      tasks = all_tasks
      idx = tasks.find_index { |t| t['id'] == task_id }
      return nil unless idx

      task = tasks[idx]
      updates.each { |k, v| task[k.to_s] = v }
      tasks[idx] = task
      save_index(tasks)
      task
    end

    # 刪除單筆任務（含檔案）
    def self.delete_task(task_id)
      dir = task_dir(task_id)
      FileUtils.rm_rf(dir) if File.directory?(dir)

      tasks = all_tasks.reject { |t| t['id'] == task_id }
      save_index(tasks)
    end

    # 強制執行筆數上限（刪超出的任務含檔案）
    def self.enforce_limit!(tasks)
      return if tasks.length <= MAX_TASKS
      to_delete = tasks[MAX_TASKS..-1] || []
      to_delete.each do |t|
        dir = task_dir(t['id'])
        FileUtils.rm_rf(dir) if File.directory?(dir)
      end
      tasks.replace(tasks[0...MAX_TASKS])
    end

    # 為清單顯示用，產生輕量摘要 + 所有檔案的本機路徑
    def self.task_summary(task)
      task_id = task['id']
      {
        'id'              => task_id,
        'created_at'      => task['created_at'],
        'stage'           => task['stage'],
        'prompt'          => task['prompt'],
        'extra_prompt'    => task['extra_prompt'],
        'duration'        => task['duration'],
        'keyframe_times'  => task['keyframe_times'],
        'fal_request_id'  => task['fal_request_id'],
        'resolution'      => task['resolution'],
        'aspect_ratio'    => task['aspect_ratio'],
        'error'           => task['error'],
        'has_structure'   => !task['structure_video'].nil?,
        'has_keyframes'   => Array(task['keyframes']).any?,
        'has_final'       => !task['final_video'].nil?,
        'structure_path'  => task['structure_video'] ? file_path(task_id, task['structure_video']) : nil,
        'keyframe_paths'  => Array(task['keyframes']).map { |k| file_path(task_id, k) }.compact,
        'final_path'      => task['final_video'] ? file_path(task_id, task['final_video']) : nil,
        'thumb_path'      => task['keyframes'] && task['keyframes'].any? ? file_path(task_id, task['keyframes'].first) : nil
      }
    end

    def self.all_summaries
      all_tasks.map { |t| task_summary(t) }
    end

    # 計算磁碟用量（用於 UI 顯示）
    def self.total_size_bytes
      total = 0
      Dir.glob(File.join(history_dir, '**', '*')).each do |f|
        total += File.size(f) if File.file?(f)
      end
      total
    rescue
      0
    end

    def self.format_size(bytes)
      return '0 B' if bytes <= 0
      units = %w[B KB MB GB]
      i = 0
      val = bytes.to_f
      while val >= 1024 && i < units.length - 1
        val /= 1024
        i += 1
      end
      "#{val.round(1)} #{units[i]}"
    end

  end
end
