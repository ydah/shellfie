# frozen_string_literal: true

require 'open3'
require 'digest'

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
        'DejaVu Sans Mono' => '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf'
      }.freeze

      @available_fonts = {}
      @mutex = Mutex.new

      def self.available_fonts(command)
        return [] if command.empty?

        @mutex.synchronize do
          @available_fonts[command] ||= Open3.capture3(command, '-list', 'font').first
                                             .scan(/^\s*Font:\s+(.+)$/).flatten.freeze
        end
      end

      def initialize(command_provider)
        @command_provider = command_provider
      end

      def resolve(font_config, italic:)
        candidates = []
        candidates << font_config[:italic_family] if italic
        candidates << font_config[:family]
        candidates << font_config[:fallback_family]
        candidates << font_config[:emoji_family]
        candidates << 'Menlo'
        candidates << 'DejaVu-Sans-Mono'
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

      def font_available?(font)
        File.exist?(font) || self.class.available_fonts(@command_provider.call).include?(font)
      end

      def font_candidates(font)
        [font, FONT_FILES[font]].compact
      end
    end
  end
end
