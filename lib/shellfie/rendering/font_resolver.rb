# frozen_string_literal: true

require 'open3'
require 'digest'
require_relative 'font_file'
require_relative '../terminal/text_metrics'

module Shellfie
  module Rendering
    class FontResolver
      TERMINAL_FONTS = '/System/Applications/Utilities/Terminal.app/Contents/Resources/Fonts'
      private_constant :TERMINAL_FONTS
      # ImageMagick draws the variable fonts of macOS in their default weight, which is light for SF Mono.
      FONT_FILES = {
        'Monaco' => '/System/Library/Fonts/Monaco.ttf',
        'SF Mono' => ["#{TERMINAL_FONTS}/SF-Mono-Regular.otf", '/System/Library/Fonts/SFNSMono.ttf'],
        'SF Mono Italic' => ["#{TERMINAL_FONTS}/SF-Mono-RegularItalic.otf", '/System/Library/Fonts/SFNSMonoItalic.ttf'],
        'SF Mono Bold' => "#{TERMINAL_FONTS}/SF-Mono-Bold.otf",
        'SF Mono Bold Italic' => "#{TERMINAL_FONTS}/SF-Mono-BoldItalic.otf",
        'Menlo' => '/System/Library/Fonts/Menlo.ttc',
        'Courier' => '/System/Library/Fonts/Courier.ttc',
        'Courier New' => '/System/Library/Fonts/Supplemental/Courier New.ttf',
        'DejaVu-Sans-Mono' => '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
        'DejaVu Sans Mono' => '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
        'Ubuntu Mono' => '/usr/share/fonts/truetype/ubuntu/UbuntuMono-R.ttf',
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

      ICON_FONT = /mono|nerd|powerline/i.freeze
      private_constant :ICON_FONT

      @available_fonts = {}
      @font_files = {}
      @font_names = {}
      @missing = {}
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

      # ImageMagick from Homebrew does not list the fonts that people install on macOS.
      def self.installed_files
        @installed_files ||= ["#{ENV.fetch('HOME', nil)}/Library/Fonts", '/Library/Fonts'].uniq.flat_map { |directory| font_files_in(directory) }.sort_by { |path| [ICON_FONT, /regular/i].map { |name| File.basename(path).match?(name) ? 0 : 1 } << path }.freeze
      end

      def self.font_files_in(directory)
        Dir.glob('**/*.{ttf,otf,ttc}', base: directory).map { |name| File.join(directory, name) }
      end

      # Finds "JetBrains Mono" as JetBrains-Mono-Regular in the list of ImageMagick, or as JetBrainsMono-Regular.ttf.
      def self.font_named(name, command)
        @font_names[command] ||= begin
          files = installed_files + font_files_in('/System/Library/Fonts')
          (available_fonts(command).keys.map { |font| [font, font] } + files.map { |path| [File.basename(path, '.*'), path] })
            .each_with_object({}) { |(label, font), names| names[plain_name(label)] ||= font }
        end
        plain = plain_name(name)
        @font_names[command][plain] || @font_names[command]["#{plain}regular"]
      end

      def self.plain_name(name)
        name.sub(/\[.*\]/, '').downcase.gsub(/[^\p{Alnum}]/, '')
      end
      private_class_method :font_files_in, :plain_name

      def self.report_missing(grapheme)
        @mutex.synchronize { @missing[grapheme] ||= :new }
      end

      # The characters that no font could draw since the last call, without those of earlier calls.
      def self.take_missing
        @mutex.synchronize do
          @missing.select { |_grapheme, state| state == :new }.keys.each { |grapheme| @missing[grapheme] = :taken }
        end
      end

      def initialize(command_provider)
        @command_provider = command_provider
        @glyph_fonts = {}
        @bold_fonts = {}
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
        candidates.push(font_config[:italic_family], "#{font_config[:family]} Italic", "#{font_config[:family]} Oblique") if italic
        candidates.concat(families(font_config))

        candidates.compact.lazy.flat_map { |candidate| font_candidates(candidate.to_s) }.first
      end

      # The bold font of the family that is used, or nil when it has none in a file of its own.
      def resolve_bold(font_config, italic:)
        @bold_fonts.fetch([font_config, italic]) do |key|
          family = families(font_config).find { |name| font_candidates(name).any? }
          styles = italic ? ['Bold Italic', 'Bold Oblique'] : ['Bold']
          fonts = styles.flat_map { |style| font_candidates("#{family} #{style}") }
          @bold_fonts[key] = family && fonts.find { |font| file_for(font) }
        end
      end

      # Themes name fonts of one operating system, so only other families are worth a warning.
      def unknown?(family)
        !FONT_FILES.key?(family) && font_candidates(family.to_s).empty?
      end

      def details(font_config)
        { regular: resolve(font_config, italic: false),
          italic: resolve(font_config, italic: true),
          bold: resolve_bold(font_config, italic: false),
          bold_italic: resolve_bold(font_config, italic: true) }.compact.transform_values do |font|
          { name: font, sha256: File.file?(font.to_s) ? Digest::SHA256.file(font).hexdigest : nil }
        end
      end

    private

      def families(font_config)
        [*font_config.values_at(:family, :fallback_family, :emoji_family), 'Menlo', 'DejaVu-Sans-Mono', 'Consolas', 'Courier'].compact.map(&:to_s)
      end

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
          first_covering(grapheme, available_fonts.values.compact) ||
          first_covering(grapheme, installed_files(grapheme)) ||
          self.class.report_missing(grapheme).then { nil }
      end

      # Fonts for other purposes have unrelated glyphs at the private codepoints of icons.
      def installed_files(grapheme)
        files = self.class.installed_files
        grapheme.match?(/\p{Co}/) ? files.select { |path| File.basename(path).match?(ICON_FONT) } : files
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
        known = [font, *FONT_FILES[font]].select { |candidate| font_available?(candidate) }
        known.empty? ? [self.class.font_named(font, @command_provider.call)].compact : known
      end
    end
  end
end
