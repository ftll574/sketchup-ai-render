# ai_render/settings.rb
# 設定管理：使用 Sketchup.write_default / read_default 持久化儲存
# 這些值會儲存在 SketchUp 的偏好設定檔，重開 SketchUp 也還在

module AIRender
  module Settings

    SECTION = 'AIRender'

    # 預設值
    DEFAULTS = {
      # OpenAI（靜態渲染）
      'api_key'        => '',
      'model'          => 'gpt-image-2',
      'quality'        => 'medium',     # low / medium / high
      'size'           => '1536x1024',  # 1024x1024, 1536x1024, 1024x1536
      'last_prompt'    => 'Photorealistic architectural rendering, golden hour lighting, professional architectural photography, highly detailed',
      'style_preset'   => 'modern_realistic',

      # fal.ai（影片生成）
      'fal_api_key'    => '',
      'video_model'    => 'bytedance/seedance-2.0/fast/reference-to-video',
      'video_resolution' => '720p',
      'video_fps'      => 24,
      'video_record_interval_ms' => 150,  # 錄製時取相機狀態的間隔

      # ffmpeg 路徑（空字串代表用 PATH 找）
      'ffmpeg_path'    => ''
    }

    # 風格預設（使用者可以快速套用）
    STYLE_PRESETS = {
      'modern_realistic' => {
        'name'   => '現代寫實',
        'prompt' => 'Photorealistic architectural rendering, modern style, soft natural lighting, professional architectural photography, highly detailed, 8k quality'
      },
      'golden_hour' => {
        'name'   => '黃昏金光',
        'prompt' => 'Photorealistic architectural rendering, golden hour lighting, warm sunset glow, long shadows, dramatic sky, professional architectural photography'
      },
      'japanese_minimal' => {
        'name'   => '日式極簡',
        'prompt' => 'Photorealistic Japanese minimalist architecture, soft diffused lighting, zen garden surroundings, natural materials, wabi-sabi aesthetic, professional architectural photography'
      },
      'night_scene' => {
        'name'   => '夜景燈光',
        'prompt' => 'Photorealistic architectural night rendering, warm interior lights glowing through windows, blue hour sky, atmospheric, cinematic lighting, professional architectural photography'
      },
      'rainy_mood' => {
        'name'   => '雨天氛圍',
        'prompt' => 'Photorealistic architectural rendering on a rainy day, wet reflective surfaces, moody atmosphere, soft grey lighting, cinematic, professional architectural photography'
      },
      'watercolor' => {
        'name'   => '水彩風格',
        'prompt' => 'Architectural watercolor illustration, soft brush strokes, pastel colors, hand-painted style, artistic rendering, loose and expressive'
      }
    }

    def self.get(key)
      Sketchup.read_default(SECTION, key, DEFAULTS[key])
    end

    def self.set(key, value)
      Sketchup.write_default(SECTION, key, value)
    end

    def self.api_key
      get('api_key').to_s
    end

    def self.api_key_configured?
      !api_key.strip.empty?
    end

    def self.fal_api_key
      get('fal_api_key').to_s
    end

    def self.fal_api_key_configured?
      !fal_api_key.strip.empty?
    end

    # 取得所有設定（用於傳給 dialog）
    def self.all
      result = {}
      DEFAULTS.each_key { |k| result[k] = get(k) }
      result
    end

  end
end
