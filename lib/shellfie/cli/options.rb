# frozen_string_literal: true

module Shellfie
  class CLI
    Options = Struct.new(
      :template,
      :force,
      :check,
      :format,
      :output,
      :interval,
      :json,
      :text,
      :command,
      :head,
      :tail,
      :highlight,
      :columns,
      :rows,
      :title,
      :theme,
      :color_scheme,
      :animate,
      :font_size,
      :scale,
      :width,
      :preset,
      :typing_rate,
      :framerate,
      :seed,
      :playback_speed,
      :overflow,
      :wrap,
      :exact_size,
      :shadow,
      :transparent,
      :headless,
      :jobs,
      :quiet,
      :verbose,
      :manifest,
      :cassette,
      :yaml,
      :idle_time_limit,
      keyword_init: true
    )
  end
end
