# frozen_string_literal: true

require 'open3'
require 'digest'
require_relative 'font_file'
require_relative '../terminal/text_metrics'

module Shellfie
  module Rendering
    class FontResolver
      FONT_FILES = {
        'Monaco' => '/System/Library/Fonts/Monaco.ttf',
        'SF Mono' => '/System/Library/Fonts/SFNSMono.ttf',
        'SF Mono Italic' => '/System/Library/Fonts/SFNSMonoItalic.ttf',
        'Menlo' => '/System/Library/Fonts/Menlo.ttc',
        'Courier' => '/System/Library/Fonts/Courier.ttc',
        'Courier New' => '/System/Library/Fonts/Supplemental/Courier New.ttf',
        'DejaVu-Sans-Mono' => '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
        'DejaVu Sans Mono' => '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
        'Cascadia Mono' => 'C:/Windows/Fonts/CascadiaMono.ttf',
        'Consolas' => 'C:/Windows/Fonts/consola.ttf'
      }.freeze
      GLYPH_FALLBACK_FILES = [
        '/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc',
        '/System/Library/Fonts/AppleSDGothicNeo.ttc',
        '/System/Library/Fonts/Menlo.ttc',
        '/System/Library/Fonts/Apple Symbols.ttf',
        '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
        '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
        '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
        'C:/Windows/Fonts/msgothic.ttc',
        'C:/Windows/Fonts/malgun.ttf',
        'C:/Windows/Fonts/seguisym.ttf'
      ].freeze
      EMOJI_FILES = [
        '/System/Library/Fonts/Apple Color Emoji.ttc',
        '/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf',
        'C:/Windows/Fonts/seguiemj.ttf'
      ].freeze

      @available_fonts = {}
      @font_files = {}
      @mutex = Mutex.new

      def self.available_fonts(command)
        return {} if command.empty?

        @mutex.synchronize do
          @available_fonts[command] ||= Open3.capture3(command, '-list', 'font').first.split(/^\s*Font:\s+/).drop(1)
                                             .to_h { |entry| [entry.lines.first.chomp, entry[/^\s*glyphs:\s+(.+)$/, 1]] }
                                             .freeze
        end
      end

      def self.font_file(path)
        @mutex.synchronize { @font_files.fetch(path) { @font_files[path] = FontFile.load(path) } }
      end

      def initialize(command_provider)
        @command_provider = command_provider
        @glyph_fonts = {}
      end

      # The FontFile to draw a grapheme with, or nil when the primary font should be used.
      def glyph_font(grapheme, primary, font_config)
        return if grapheme.ascii_only? && !grapheme.match?(/[^ -~]/)

        @glyph_fonts.fetch([grapheme, primary]) do |key|
          @glyph_fonts[key] = find_glyph_font(grapheme, primary, font_config)
        end
      end

      def file_for(font)
        path = font && (File.file?(font) ? font : available_fonts[font])
        path && self.class.font_file(path)
      end

      def resolve(font_config, italic:)
        candidates = []
        candidates.push(font_config[:italic_family], "#{font_config[:family]} Italic") if italic
        candidates << font_config[:family]
        candidates << font_config[:fallback_family]
        candidates << font_config[:emoji_family]
        candidates << 'Menlo'
        candidates << 'DejaVu-Sans-Mono'
        candidates << 'Consolas'
        candidates << 'Courier'

        candidates.compact.flat_map { |candidate| font_candidates(candidate.to_s) }
                  .find { |candidate| font_available?(candidate) }
      end

      def details(font_config)
        { regular: resolve(font_config, italic: false),
          italic: resolve(font_config, italic: true) }.transform_values do |font|
          { name: font, sha256: File.file?(font.to_s) ? Digest::SHA256.file(font).hexdigest : nil }
        end
      end

    private

      def available_fonts
        self.class.available_fonts(@command_provider.call)
      end

      def find_glyph_font(grapheme, primary, font_config)
        emoji = Terminal::TextMetrics.emoji_presentation?(grapheme)
        if emoji
          font = first_covering(grapheme, configured_files(font_config[:emoji_family]) + EMOJI_FILES)
          return font if font
        end
        primary_file = file_for(primary)
        return if primary_file.nil? || primary_file.covers?(grapheme)

        first_covering(grapheme, configured_files(font_config[:fallback_family]) + GLYPH_FALLBACK_FILES) ||
          first_covering(grapheme, available_fonts.values.compact)
      end

      def configured_files(name)
        font_candidates(name.to_s).filter_map { |candidate| File.file?(candidate) ? candidate : available_fonts[candidate] }
      end

      def first_covering(grapheme, paths)
        paths.uniq.lazy.select { |path| File.file?(path) }.filter_map { |path| self.class.font_file(path) }
             .find { |font| font.covers?(grapheme) && (!font.color? || font.bitmap_path(grapheme, 1)) }
      end

      def font_available?(font)
        File.exist?(font) || available_fonts.key?(font)
      end

      def font_candidates(font)
        [font, FONT_FILES[font]].compact
      end
    end
  end
end
