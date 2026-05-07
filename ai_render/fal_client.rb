# ai_render/fal_client.rb
# fal.ai API 客戶端
#
# 流程：
# 1. POST /storage/upload/initiate -> 取得上傳 URL
# 2. PUT 檔案到上傳 URL -> 取得公開 URL
# 3. POST 模型端點 (queue) -> 取得 request_id
# 4. GET 狀態端點 -> 輪詢直到 COMPLETED
# 5. GET 結果端點 -> 取得影片 URL
# 6. 下載影片到本機

require 'net/http'
require 'uri'
require 'json'
require 'base64'

module AIRender
  module FalClient

    QUEUE_BASE = 'https://queue.fal.run'
    REST_BASE  = 'https://rest.alpha.fal.ai'  # 用於 storage

    # ===========================================================
    # 公開：執行 reference-to-video，回傳本機影片路徑
    # ===========================================================
    #
    # opts:
    #   prompt:       文字描述
    #   image_paths:  寫實關鍵幀的本機路徑陣列（最多 9 張）
    #   video_path:   結構影片的本機路徑（最多 1-3 段）
    #   resolution:   '480p' / '720p' / '1080p'
    #   duration:     秒數，'auto' 或 4-15 整數
    #   aspect_ratio: '16:9' / '9:16' / '1:1' / 'auto'
    #   on_status:    callback(message_string)
    #   on_submitted: callback(submit_response_hash) — 任務剛提交、尚未完成時呼叫；
    #                 收到的物件含 request_id / status_url / response_url，
    #                 可立刻寫入歷史紀錄以備續傳
    # 回傳：產出影片的本機 mp4 路徑
    def self.reference_to_video(opts)
      api_key = Settings.fal_api_key
      raise "尚未設定 fal.ai API Key" if api_key.strip.empty?

      on_status    = opts[:on_status]    || ->(_msg) {}
      on_submitted = opts[:on_submitted] || ->(_resp) {}

      # Step 1: 上傳所有圖片
      image_urls = []
      Array(opts[:image_paths]).each_with_index do |path, i|
        on_status.call("上傳關鍵幀 #{i + 1}/#{opts[:image_paths].length}...")
        image_urls << upload_file(path, api_key: api_key)
      end

      # Step 2: 上傳結構影片
      on_status.call("上傳結構影片（可能需要 30 秒）...")
      video_url = upload_file(opts[:video_path], api_key: api_key)

      # Step 3: 組合 prompt（用 @Image1, @Video1 引用）
      prompt = build_prompt(opts[:prompt], image_urls.length)

      # Step 4: 提交任務
      model    = Settings.get('video_model') || 'bytedance/seedance-2.0/fast/reference-to-video'
      payload  = {
        'prompt'        => prompt,
        'image_urls'    => image_urls,
        'video_urls'    => [video_url],
        'resolution'    => opts[:resolution]    || Settings.get('video_resolution') || '720p',
        'duration'      => opts[:duration]      || 'auto',
        'aspect_ratio'  => opts[:aspect_ratio]  || '16:9'
      }

      on_status.call("提交任務到 fal.ai...")
      submit_response = submit_job(model: model, payload: payload, api_key: api_key)
      request_id = submit_response['request_id']
      on_status.call("任務已排入佇列（ID: #{request_id[0..7]}...）")

      # 把 submit response 立刻交給 on_submitted callback，
      # 讓上層（VideoPipeline）能在輪詢前就把 request_id 寫入歷史
      on_submitted.call(submit_response)

      # Step 5: 輪詢（用 fal 回傳的 URL，不要自己拼）
      result = poll_job(
        submit_response: submit_response,
        model:           model,
        api_key:         api_key,
        on_status:       on_status
      )

      # Step 6: 下載結果
      video_result_url = result.dig('video', 'url')
      raise "API 回傳沒有影片 URL：#{result.inspect[0..300]}" unless video_result_url

      on_status.call("下載產出影片...")
      output_path = File.join(Capture.temp_dir, "ai_video_#{Time.now.strftime('%Y%m%d_%H%M%S')}.mp4")
      download_file(video_result_url, output_path)

      output_path
    end

    # ===========================================================
    # 公開：續傳任務（用儲存的 request_id 重新拉結果，不重新提交）
    # ===========================================================
    #
    # 使用情境：fal 任務提交後，網路中斷、視窗關閉、輪詢失敗等
    # 都會留下 request_id 但沒有結果。此方法讓使用者直接拉結果，
    # 不重新提交（不會被收第二次費）。
    #
    # 注意：fal 預設保留結果 24 小時，超過就不能用 request_id 拉了。
    def self.resume_job(request_id:, model:, status_url: nil, response_url: nil, on_status: nil)
      api_key = Settings.fal_api_key
      raise "尚未設定 fal.ai API Key" if api_key.strip.empty?
      on_status ||= ->(_msg) {}

      # 模擬一個 submit_response 結構給 poll_job 用
      pseudo_submit = {
        'request_id'   => request_id,
        'status_url'   => status_url,
        'response_url' => response_url
      }

      on_status.call("續傳任務 #{request_id[0..7]}...")
      result = poll_job(
        submit_response: pseudo_submit,
        model:           model,
        api_key:         api_key,
        on_status:       on_status
      )

      video_result_url = result.dig('video', 'url')
      raise "API 回傳沒有影片 URL：#{result.inspect[0..300]}" unless video_result_url

      on_status.call("下載產出影片...")
      output_path = File.join(Capture.temp_dir, "ai_video_resumed_#{Time.now.strftime('%Y%m%d_%H%M%S')}.mp4")
      download_file(video_result_url, output_path)

      output_path
    end

    # ===========================================================
    # 內部：上傳檔案到 fal storage
    # ===========================================================
    #
    # fal.ai 的 storage 上傳流程：
    # 1. POST https://rest.alpha.fal.ai/storage/upload/initiate
    #    body: { file_name, content_type }
    #    -> 回傳 { upload_url, file_url }
    # 2. PUT 檔案 bytes 到 upload_url
    # 3. file_url 即為可用的公開 URL
    def self.upload_file(path, api_key:)
      raise "找不到檔案：#{path}" unless File.exist?(path)

      filename     = File.basename(path)
      content_type = mime_type(path)

      # Step 1: initiate
      uri = URI("#{REST_BASE}/storage/upload/initiate")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.read_timeout = 60

      req                  = Net::HTTP::Post.new(uri.request_uri)
      req['Authorization'] = "Key #{api_key}"
      req['Content-Type']  = 'application/json'
      req.body             = { 'file_name' => filename, 'content_type' => content_type }.to_json

      resp = http.request(req)
      unless resp.code.to_i == 200
        raise "fal storage initiate 失敗 (#{resp.code})：#{resp.body[0..300]}"
      end

      data       = JSON.parse(resp.body)
      upload_url = data['upload_url']
      file_url   = data['file_url']
      raise "fal storage initiate 回應異常：#{data.inspect}" unless upload_url && file_url

      # Step 2: PUT 檔案到 upload_url
      put_uri  = URI(upload_url)
      put_http = Net::HTTP.new(put_uri.host, put_uri.port)
      put_http.use_ssl     = (put_uri.scheme == 'https')
      put_http.read_timeout = 600  # 大檔案要久

      put_req                 = Net::HTTP::Put.new(put_uri.request_uri)
      put_req['Content-Type'] = content_type
      put_req.body            = File.binread(path)

      put_resp = put_http.request(put_req)
      unless (200..299).include?(put_resp.code.to_i)
        raise "上傳檔案到 fal 失敗 (#{put_resp.code})：#{put_resp.body[0..300]}"
      end

      file_url
    end

    def self.mime_type(path)
      case File.extname(path).downcase
      when '.png'  then 'image/png'
      when '.jpg', '.jpeg' then 'image/jpeg'
      when '.mp4'  then 'video/mp4'
      when '.mov'  then 'video/quicktime'
      when '.webp' then 'image/webp'
      else 'application/octet-stream'
      end
    end

    # ===========================================================
    # 內部：提交任務、輪詢、下載
    # ===========================================================

    def self.submit_job(model:, payload:, api_key:)
      uri = URI("#{QUEUE_BASE}/#{model}")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.read_timeout = 60

      req                  = Net::HTTP::Post.new(uri.request_uri)
      req['Authorization'] = "Key #{api_key}"
      req['Content-Type']  = 'application/json'
      req.body             = payload.to_json

      resp = http.request(req)
      unless resp.code.to_i == 200
        raise format_error(resp, '提交任務')
      end

      data = JSON.parse(resp.body)
      raise "提交任務回應沒有 request_id：#{data.inspect[0..300]}" unless data['request_id']

      # fal 提交成功時會回傳 request_id, status_url, response_url, cancel_url
      # 直接保留整個物件供後續使用，避免自己拼 URL 出錯
      data
    end

    def self.poll_job(submit_response:, model:, api_key:, on_status:, max_seconds: 600)
      # 優先使用 fal 回傳的 URL（最可靠），失敗才退回自己拼
      # fal 的 URL 結構：queue.fal.run/{namespace}/{model-name}/requests/{id}[/status]
      # 例如 model="bytedance/seedance-2.0/fast/reference-to-video"
      # 對應的 URL 只取前兩段："bytedance/seedance-2.0"
      status_url = submit_response['status_url'] || begin
        request_id = submit_response['request_id']
        parts = model.split('/')
        # 取前兩段（namespace + model-name），不包含 endpoint variant
        base = parts[0..1].join('/')
        "#{QUEUE_BASE}/#{base}/requests/#{request_id}/status"
      end

      response_url = submit_response['response_url'] || begin
        request_id = submit_response['request_id']
        parts = model.split('/')
        base = parts[0..1].join('/')
        "#{QUEUE_BASE}/#{base}/requests/#{request_id}"
      end

      start = Time.now

      loop do
        elapsed = Time.now - start
        raise "等待逾時（>#{max_seconds}s），請重試或檢查 fal.ai" if elapsed > max_seconds

        resp = http_get(status_url, api_key)
        data = JSON.parse(resp.body) rescue {}

        status = data['status']
        case status
        when 'COMPLETED'
          on_status.call("任務完成，取得結果...")
          # 結果用 response_url，不要用 status_url
          result_resp = http_get(response_url, api_key)
          return JSON.parse(result_resp.body)
        when 'IN_PROGRESS', 'IN_QUEUE'
          queue_pos = data['queue_position']
          msg = if status == 'IN_QUEUE'
                  queue_pos ? "排隊中（位置 #{queue_pos}），已等候 #{elapsed.to_i}s" : "排隊中，已等候 #{elapsed.to_i}s"
                else
                  "AI 生成中，已等候 #{elapsed.to_i}s"
                end
          on_status.call(msg)
        else
          raise "任務狀態異常：#{status} #{data.inspect[0..300]}"
        end

        sleep(elapsed < 30 ? 2 : 5)
      end
    end

    def self.http_get(url, api_key)
      uri  = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.read_timeout = 60

      req                  = Net::HTTP::Get.new(uri.request_uri)
      req['Authorization'] = "Key #{api_key}"

      resp = http.request(req)
      # 200 OK = 任務完成 / 一般成功
      # 202 Accepted = 任務還在處理中（fal 對 IN_QUEUE / IN_PROGRESS 回 202）
      unless resp.code.to_i == 200 || resp.code.to_i == 202
        raise format_error(resp, '查詢狀態', url)
      end
      resp
    end

    def self.download_file(url, path)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        http.read_timeout = 600
        request = Net::HTTP::Get.new(uri.request_uri)
        http.request(request) do |response|
          raise "下載失敗 (#{response.code})" unless response.code.to_i == 200
          File.open(path, 'wb') do |f|
            response.read_body { |chunk| f.write(chunk) }
          end
        end
      end
      raise "下載檔案不完整" unless File.exist?(path) && File.size(path) > 0
    end

    def self.format_error(resp, action, url = nil)
      msg = begin
              JSON.parse(resp.body)['detail'] || resp.body[0..400]
            rescue
              resp.body[0..400]
            end
      url_info = url ? "\nURL: #{url}" : ""
      case resp.code.to_i
      when 401 then "fal.ai API Key 無效，請至「設定」確認。"
      when 402 then "fal.ai 額度不足，請至 fal.ai dashboard 加值。"
      when 404 then "fal.ai 找不到資源 (404)：模型 ID 或 request ID 可能錯誤#{url_info}"
      when 405 then "fal.ai HTTP 方法錯誤 (405)：通常是 URL 路徑不對或模型 ID 錯誤。#{url_info}\n#{msg}"
      when 422 then "請求參數錯誤：#{msg}"
      when 429 then "請求過於頻繁，稍後再試。"
      else "fal.ai #{action}失敗 (#{resp.code})：#{msg}#{url_info}"
      end
    end

    # ===========================================================
    # Prompt 組合
    # ===========================================================
    def self.build_prompt(user_prompt, image_count)
      # 引用所有上傳的圖片與影片
      image_refs = (1..image_count).map { |i| "@Image#{i}" }.join(', ')
      base = "Render the camera motion from @Video1 in the photorealistic visual style of #{image_refs}. Preserve the exact camera path and timing of @Video1. Do not change the geometry, layout, or composition of the scene."

      if user_prompt && !user_prompt.strip.empty?
        "#{base} Additional style guidance: #{user_prompt.strip}"
      else
        base
      end
    end

  end
end
