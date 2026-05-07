# ai_render/main.rb
# 主程式：載入所有模組、註冊選單與工具列

require 'sketchup.rb'

module AIRender

  PLUGIN_DIR = File.dirname(__FILE__)

  # 載入所有子模組（順序：底層 → 上層）
  require File.join(PLUGIN_DIR, 'settings.rb')
  require File.join(PLUGIN_DIR, 'capture.rb')
  require File.join(PLUGIN_DIR, 'history.rb')        # 歷史紀錄
  require File.join(PLUGIN_DIR, 'api_client.rb')     # OpenAI
  require File.join(PLUGIN_DIR, 'recorder.rb')       # 運鏡錄製
  require File.join(PLUGIN_DIR, 'fal_client.rb')     # fal.ai
  require File.join(PLUGIN_DIR, 'video_pipeline.rb') # 三階段流程
  require File.join(PLUGIN_DIR, 'dialog.rb')

  unless file_loaded?(__FILE__)

    # 主選單
    menu = UI.menu('Extensions').add_submenu('AI Render')

    menu.add_item('單張渲染...') {
      Dialog.show_render_dialog
    }

    menu.add_item('環繞影片...') {
      Dialog.show_video_dialog
    }

    menu.add_item('歷史紀錄...') {
      Dialog.show_history_dialog
    }

    menu.add_separator

    menu.add_item('設定...') {
      Dialog.show_settings_dialog
    }

    menu.add_separator

    menu.add_item('關於 AI Render') {
      UI.messagebox(
        "AI Render v#{PLUGIN_VERSION}\n\n" \
        "● 單張渲染：用 OpenAI gpt-image-2 把當前視角渲染成寫實圖\n" \
        "● 環繞影片：錄製 SketchUp 運鏡 → AI 渲染關鍵幀 → Seedance 2.0 生成最終影片\n" \
        "● 歷史紀錄：保留每次任務的中間產物，可續傳失敗的 fal 任務、重用關鍵幀\n\n" \
        "需要 OpenAI 與 fal.ai 的 API key、以及 ffmpeg。"
      )
    }

    # 工具列
    toolbar = UI::Toolbar.new('AI Render')

    cmd_render = UI::Command.new('AI Render') {
      Dialog.show_render_dialog
    }
    cmd_render.tooltip          = '單張渲染'
    cmd_render.status_bar_text  = '用 gpt-image-2 渲染目前視角'
    toolbar.add_item(cmd_render)

    cmd_video = UI::Command.new('AI Video') {
      Dialog.show_video_dialog
    }
    cmd_video.tooltip          = '環繞影片'
    cmd_video.status_bar_text  = '錄製運鏡 + AI 生成寫實影片'
    toolbar.add_item(cmd_video)

    cmd_history = UI::Command.new('History') {
      Dialog.show_history_dialog
    }
    cmd_history.tooltip          = '歷史紀錄'
    cmd_history.status_bar_text  = '查看與續傳之前的任務'
    toolbar.add_item(cmd_history)

    toolbar.show

    file_loaded(__FILE__)
  end

end
