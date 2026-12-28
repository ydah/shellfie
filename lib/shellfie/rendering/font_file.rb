# frozen_string_literal: true

require 'tempfile'

module Shellfie
  module Rendering
    # Reads just enough of a TrueType/OpenType file to answer which glyphs it has, how wide they are,
    # and what PNG a color emoji font stores for a glyph (sbix and CBDT tables).
    class FontFile
      SFNT_VERSIONS = ["\x00\x01\x00\x00".b, 'OTTO'.b, 'true'.b].freeze
      PNG_SIGNATURE = "\x89PNG".b.freeze
      FAMILY_MEMBERS = { 0x1f468 => 0x1f9d1, 0x1f469 => 0x1f9d1, 0x1f9d1 => 0x1f9d1,
                         0x1f466 => 0x1f9d2, 0x1f467 => 0x1f9d2, 0x1f9d2 => 0x1f9d2 }.freeze
      ZERO_WIDTH = /[\u200d\u{1f3fb}-\u{1f3ff}\u{e0020}-\u{e007f}\p{Mn}\p{Me}]/

      def self.load(path)
        new(path)
      rescue SystemCallError, NoMethodError, RangeError, ArgumentError, TypeError
        nil
      end

      attr_reader :path

      def initialize(path)
        @path = path
        @tables = read_tables
        @segments, @groups = read_character_map
        @mutex = Mutex.new
        @bitmaps = {}
        @advances = {}
      end

      def covers?(grapheme)
        grapheme.gsub(ZERO_WIDTH, '').each_codepoint.all? { |codepoint| glyph_id(codepoint).positive? }
      end

      def advance(character)
        @mutex.synchronize { @advances[character] ||= read_advance(character) }
      end

      def color?
        @tables.key?('sbix') || @tables.key?('CBDT')
      end

      def bitmap_path(grapheme, size)
        return unless color?

        @mutex.synchronize do
          glyph = emoji_glyph(grapheme)
          glyph && @bitmaps.fetch([glyph, size]) { |key| @bitmaps[key] = write_bitmap(glyph, size) }&.path
        end
      end

      private

      # Flags and keycaps mean nothing without their composed glyph. Other sequences fall back to their first emoji,
      # such as the couples that Apple Color Emoji assembles from separate halves.
      def emoji_glyph(grapheme)
        codepoints = grapheme.codepoints - [0xfe0f]
        composed = @tables.key?('GSUB') ? ligatures[codepoints.map { |codepoint| glyph_id(codepoint) }] : named_glyph(codepoints)
        composed || (glyph_id(codepoints.first) unless grapheme.match?(/[\u{1f1e6}-\u{1f1ff}\u20e3]/))
      end

      # Apple Color Emoji names composed glyphs by code points, skin tones, gender, and direction: u1F3C3.3.W.u27A1.
      def named_glyph(codepoints)
        modifiers = codepoints.grep(0x1f3fb..0x1f3ff)
        tones = modifiers.map { |tone| tone - 0x1f3fa }.join
        suffix = codepoints.filter_map { |codepoint| { 0x2640 => '.W', 0x2642 => '.M', 0x27a1 => '.u27A1' }[codepoint] }.join
        name = (codepoints - modifiers - [0x200d, 0x2640, 0x2642, 0x27a1]).map { |codepoint| format('u%04X', codepoint) }.join('_')
        ["#{name}.#{tones.empty? ? 0 : tones}#{suffix}", "#{name}#{suffix}"].filter_map { |candidate| glyph_names[candidate] }.first ||
          family_glyph(codepoints - [0x200d])
      end

      # Apple Color Emoji draws every family of men, women, boys, and girls as the same adults and children.
      def family_glyph(codepoints)
        members = FAMILY_MEMBERS.values_at(*codepoints)
        return unless members.size > 1 && members.all?

        name = members.map { |member| format('u%04X', member) }.join('_')
        glyph_names[name == 'u1F9D1_u1F9D1_u1F9D2' ? 'u1F46A' : name]
      end

      def glyph_names
        @glyph_names ||= begin
          post = @tables.key?('post') ? read('post', 0, @tables['post'].last) : ''.b
          post.start_with?("\x00\x02\x00\x00".b) ? read_glyph_names(post) : {}
        end
      end

      def read_glyph_names(post)
        count = post[32, 2].unpack1('n')
        names = []
        position = 34 + (count * 2)
        while (length = post.getbyte(position))
          names << post[position + 1, length]
          position += length + 1
        end
        post[34, count * 2].unpack('n*').each_with_index.filter_map { |index, glyph| [names[index - 258], glyph] if index >= 258 }.to_h
      end

      # Maps the glyph sequence of every ligature substitution to its composed glyph.
      def ligatures
        @ligatures ||= begin
          table = read('GSUB', 0, @tables['GSUB'].last)
          list = table[8, 2].unpack1('n')
          offsets(table, list).each_with_object({}) do |lookup, result|
            next unless table[lookup, 2].unpack1('n') == 4

            offsets(table, lookup, 4).each { |subtable| result.replace(read_ligatures(table, subtable).merge(result)) }
          end
        end
      end

      def read_ligatures(table, subtable)
        firsts = read_coverage(table, subtable + table[subtable + 2, 2].unpack1('n'))
        sets = offsets(table, subtable, 4)
        firsts.zip(sets).each_with_object({}) do |(first, set), result|
          offsets(table, set).each do |ligature|
            glyph, size = table[ligature, 4].unpack('nn')
            result[[first, *table[ligature + 4, (size - 1) * 2].unpack('n*')]] ||= glyph
          end
        end
      end

      def read_coverage(table, position)
        format, count = table[position, 4].unpack('nn')
        return table[position + 4, count * 2].unpack('n*') if format == 1

        table[position + 4, count * 6].unpack('n*').each_slice(3).flat_map { |first, last, _index| (first..last).to_a }
      end

      def offsets(table, base, skip = 0)
        count = table[base + skip, 2].unpack1('n')
        table[base + skip + 2, count * 2].unpack('n*').map { |offset| base + offset }
      end

      def bytes(offset, length)
        File.binread(path, length, offset) || ''.b
      end

      def read(table, offset, length)
        bytes(@tables.fetch(table).first + offset, length)
      end

      def read_advance(character)
        metrics = read('hhea', 34, 2).unpack1('n')
        index = [glyph_id(character.ord), metrics - 1].min
        read('hmtx', index * 4, 2).unpack1('n').to_f / read('head', 18, 2).unpack1('n')
      end

      def read_tables
        header = bytes(0, 16)
        start = header.start_with?('ttcf') ? header[12, 4].unpack1('N') : 0
        version, count = bytes(start, 6).unpack('a4n')
        raise ArgumentError, "Unsupported font: #{path}" unless SFNT_VERSIONS.include?(version)

        bytes(start + 12, count * 16).unpack('a4x4NN' * count).each_slice(3).to_h do |tag, offset, length|
          [tag, [offset, length]]
        end
      end

      def read_character_map
        count = read('cmap', 2, 2).unpack1('n')
        records = read('cmap', 4, count * 8).unpack('nnN' * count).each_slice(3).to_a
        unicode = records.select { |platform, encoding, _offset| platform.zero? || (platform == 3 && [1, 10].include?(encoding)) }
        formats = unicode.map(&:last).uniq.to_h { |offset| [read('cmap', offset, 2).unpack1('n'), offset] }
        raise ArgumentError, "Font has no Unicode character map: #{path}" unless formats.key?(4) || formats.key?(12)

        [formats.key?(4) ? read_segments(formats[4]) : [], formats.key?(12) ? read_groups(formats[12]) : []]
      end

      def read_segments(offset)
        length, _language, doubled = read('cmap', offset + 2, 6).unpack('nnn')
        count = doubled / 2
        table = read('cmap', offset, length)
        ends = table[14, doubled].unpack('n*')
        starts, deltas, range_offsets = Array.new(3) { |index| table[16 + (doubled * (index + 1)), doubled].unpack('n*') }
        Array.new(count) do |index|
          glyphs = nil
          unless range_offsets[index].zero?
            position = 16 + (doubled * 3) + (index * 2) + range_offsets[index]
            glyphs = table[position, (ends[index] - starts[index] + 1) * 2].to_s.unpack('n*')
          end
          [starts[index], ends[index], deltas[index], glyphs]
        end
      end

      def read_groups(offset)
        count = read('cmap', offset + 12, 4).unpack1('N')
        read('cmap', offset + 16, count * 12).unpack('N*').each_slice(3).to_a
      end

      def glyph_id(codepoint)
        group = @groups.bsearch { |_first, last, _glyph| last >= codepoint }
        return group[2] + codepoint - group[0] if group && group[0] <= codepoint

        first, _last, delta, glyphs = @segments.bsearch { |_start, last, _delta, _glyphs| last >= codepoint }
        return 0 unless first && first <= codepoint
        return (codepoint + delta) & 0xffff unless glyphs

        glyph = glyphs[codepoint - first].to_i
        glyph.zero? ? 0 : (glyph + delta) & 0xffff
      end

      def write_bitmap(glyph, size)
        png = @tables.key?('sbix') ? sbix_png(glyph, size) : cbdt_png(glyph)
        return unless png&.start_with?(PNG_SIGNATURE)

        file = Tempfile.new(['shellfie-emoji', '.png'], binmode: true)
        file.write(png)
        file.close
        file
      end

      def sbix_png(glyph, size)
        count = read('sbix', 4, 4).unpack1('N')
        strikes = read('sbix', 8, count * 4).unpack('N*').to_h { |offset| [read('sbix', offset, 2).unpack1('n'), offset] }
        strike = strikes[strikes.keys.select { |ppem| ppem >= size }.min || strikes.keys.max]
        first, last = read('sbix', strike + 4 + (glyph * 4), 8).unpack('NN')
        return if last - first <= 8

        type = read('sbix', strike + first + 4, 4)
        data = read('sbix', strike + first + 8, last - first - 8)
        # ponytail: follows references to mirrored glyphs without mirroring them.
        %w[dupe flip].include?(type) ? sbix_png(data.unpack1('n'), size) : data
      end

      def cbdt_png(glyph)
        array_offset, _size, count = read('CBLC', 8, 12).unpack('NNN')
        first, _last, extra = read('CBLC', array_offset, count * 8).unpack('nnN' * count).each_slice(3).find do |from, to, _offset|
          glyph.between?(from, to)
        end
        return unless first

        subtable = array_offset + extra
        index_format, image_format, image_offset = read('CBLC', subtable, 8).unpack('nnN')
        width, directive = { 1 => [4, 'NN'], 3 => [2, 'nn'] }[index_format]
        prefix = { 17 => 5, 18 => 8, 19 => 0 }[image_format]
        return unless width && prefix

        start, finish = read('CBLC', subtable + 8 + ((glyph - first) * width), width * 2).unpack(directive)
        return if finish <= start

        length = read('CBDT', image_offset + start + prefix, 4).unpack1('N')
        read('CBDT', image_offset + start + prefix + 4, length)
      end
    end
  end
end
