# ai_render.rb
# SketchUp Plugin Entry Point
# 這個檔案是 SketchUp 載入插件的入口，必須放在 Plugins 資料夾根目錄

require 'sketchup.rb'
require 'extensions.rb'

module AIRender

  PLUGIN_NAME    = 'AI Render'
  PLUGIN_VERSION = '0.1.0'
  PLUGIN_AUTHOR  = 'Your Name'

  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new(PLUGIN_NAME, 'ai_render/main.rb')
    ext.version     = PLUGIN_VERSION
    ext.creator     = PLUGIN_AUTHOR
    ext.description = '使用 OpenAI gpt-image-2 將 SketchUp 視窗渲染成寫實圖像'
    Sketchup.register_extension(ext, true)
    file_loaded(__FILE__)
  end

end
