# ai_render/api_client.rb
# OpenAI API 呼叫模組
#
# 我們用 /v1/images/edits 端點，把 SketchUp 截圖當參考圖，
# AI 會根據截圖的構圖 + 你的 prompt 重繪一張寫實渲染圖。
#
# SketchUp 內建 Ruby（通常是 2.7 或 3.x）有 net/http 標準函式庫，
# 但要自己處理 multipart/form-data 上傳。

require 'net/http'
require 'uri'
require 'json'
require 'securerandom'
require 'base64'

module AIRender
  module APIClient

    API_HOST     = 'api.openai.com'
    API_PATH     = '/v1/images/edits'
    DEFAULT_MODEL = 'gpt-image-2'

    # 主要的對外方法
    # image_path: SketchUp 截圖的路徑
    # prompt:     使用者的文字描述
    # options:    { model:, size:, quality: }
    # 回傳：渲染結果的本機 PNG 檔案路徑
    def self.render(image_path:, prompt:, options: {})
      api_key = Settings.api_key
      raise "尚未設定 OpenAI API Key，請先到「設定」頁面填入" if api_key.strip.empty?

      raise "找不到截圖檔案：#{image_path}" unless File.exist?(image_path)

      model   = options[:model]   || Settings.get('model')   || DEFAULT_MODEL
      size    = options[:size]    || Settings.get('size')    || '1536x1024'
      quality = options[:quality] || Settings.get('quality') || 'medium'

      # 構造 multipart 請求
      boundary = "----AIRenderBoundary#{SecureRandom.hex(8)}"
      body     = build_multipart_body(
        boundary: boundary,
        image_path: image_path,
        prompt: prompt,
        model: model,
        size: size,
        quality: quality
      )

      # 發送請求
      response_json = send_request(api_key: api_key, boundary: boundary, body: body)

      # 解析回應，把 base64 圖片存成檔案
      save_result_image(response_json)
    end

    # ---- 私有方法 ----

    def self.build_multipart_body(boundary:, image_path:, prompt:, model:, size:, quality:)
      # 用二進位字串組裝 multipart body
      body = String.new.force_encoding('ASCII-8BIT')

      # 加入文字欄位
      add_form_field(body, boundary, 'model',   model)
      add_form_field(body, boundary, 'prompt',  prompt)
      add_form_field(body, boundary, 'size',    size)
      add_form_field(body, boundary, 'quality', quality)
      add_form_field(body, boundary, 'n',       '1')

      # 加入圖片檔案
      image_bytes = File.binread(image_path)
      filename    = File.basename(image_path)

      body << "--#{boundary}\r\n".b
      body << %Q(Content-Disposition: form-data; name="image"; filename="#{filename}"\r\n).b
      body << "Content-Type: image/png\r\n\r\n".b
      body << image_bytes
      body << "\r\n".b

      # 結束
      body << "--#{boundary}--\r\n".b
      body
    end

    def self.add_form_field(body, boundary, name, value)
      body << "--#{boundary}\r\n".b
      body << %Q(Content-Disposition: form-data; name="#{name}"\r\n\r\n).b
      body << value.to_s.b
      body << "\r\n".b
    end

    # 標記為可重試的暫時性錯誤（5xx、超時、連線中斷）
    class TransientError < StandardError; end

    def self.send_request(api_key:, boundary:, body:, max_retries: 2)
      attempt = 0
      begin
        attempt += 1
        do_send_request(api_key: api_key, boundary: boundary, body: body)
      rescue TransientError => e
        if attempt <= max_retries
          # 指數退避：第 1 次 retry 等 3s、第 2 次等 8s
          wait = attempt == 1 ? 3 : 8
          puts "AIRender: OpenAI 暫時性錯誤，#{wait}s 後重試（第 #{attempt}/#{max_retries} 次）：#{e.message[0..120]}"
          sleep(wait)
          retry
        else
          # 重試耗盡，把 transient 改成一般錯誤丟出
          raise "OpenAI 伺服器暫時性錯誤（已重試 #{max_retries} 次仍失敗）：#{e.message}\n\n通常是 OpenAI 服務繁忙，可稍後再試一次。"
        end
      end
    end

    def self.do_send_request(api_key:, boundary:, body:)
      uri = URI("https://#{API_HOST}#{API_PATH}")

      http             = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl     = true
      http.read_timeout = 300  # 5 分鐘，gpt-image-2 high quality 可能需要時間
      http.open_timeout = 30

      request                  = Net::HTTP::Post.new(uri.request_uri)
      request['Authorization'] = "Bearer #{api_key}"
      request['Content-Type']  = "multipart/form-data; boundary=#{boundary}"
      request.body             = body

      begin
        response = http.request(request)
      rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, Errno::ECONNREFUSED, EOFError => e
        # 網路層的暫時性錯誤
        raise TransientError, "網路連線中斷：#{e.class.name} #{e.message}"
      rescue => e
        raise "網路連線錯誤：#{e.message}\n\n請檢查網路或防火牆設定。"
      end

      case response.code.to_i
      when 200
        JSON.parse(response.body)
      when 401
        raise "API Key 無效或未授權。請到「設定」確認 API Key 正確。"
      when 403
        raise "您的 OpenAI 帳號可能尚未通過組織驗證（gpt-image-2 需要驗證）。\n請至 platform.openai.com 完成 verification。"
      when 429
        # 429 也視為暫時性，但用更長等待時間
        raise TransientError, "請求過於頻繁 (429)：#{response.body[0..200]}"
      when 400
        msg = (JSON.parse(response.body)['error']['message'] rescue response.body)
        raise "請求格式錯誤：#{msg}"
      when 500, 502, 503, 504
        # OpenAI 伺服器端錯誤 — 可重試
        msg = (JSON.parse(response.body)['error']['message'] rescue response.body[0..300])
        raise TransientError, "OpenAI #{response.code}：#{msg}"
      else
        raise "API 錯誤 (#{response.code})：#{response.body[0..500]}"
      end
    end

    def self.save_result_image(response_json)
      data = response_json['data']
      raise "API 回傳內容異常：#{response_json.inspect[0..500]}" if data.nil? || data.empty?

      first      = data.first
      b64        = first['b64_json']
      url        = first['url']

      out_path = Capture.result_path

      if b64 && !b64.empty?
        File.binwrite(out_path, Base64.decode64(b64))
      elsif url
        # 有些情況會回 URL 而不是 base64，下載下來
        download_to_file(url, out_path)
      else
        raise "API 回應沒有圖片資料"
      end

      raise "結果檔案儲存失敗" unless File.exist?(out_path) && File.size(out_path) > 0
      out_path
    end

    def self.download_to_file(url, path)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        request = Net::HTTP::Get.new(uri.request_uri)
        http.request(request) do |response|
          File.open(path, 'wb') { |f| response.read_body { |chunk| f.write(chunk) } }
        end
      end
    end

  end
end
