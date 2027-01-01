# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/terminal/screen'

RSpec.describe Shellfie::Terminal::Screen do
  it 'changes its size within the largest one' do
    resize = described_class.method(:resize_sequence)
    screen = described_class.new(columns: 20, rows: 4)

    screen.feed("one\r\ntwo\r\nabc日本\e7\e[?1049h#{resize.call(4, 2)}")
    expect(screen.feed("\tx\r\n12345").lines).to eq(%w[1234 5])
    expect(screen.feed("\e[?1049l").lines).to eq(%w[two abc])
    expect(screen.feed("#{resize.call(20, 4)}\r\n\tx\e8y").lines).to eq(['two', 'abc', '       yx'])
    expect([screen.columns, screen.rows]).to eq([20, 4])
    expect(screen.feed("#{resize.call(999, 0)}\e[2J\e[H#{'z' * 21}").lines).to eq(['z'])
  end

  it 'does not crash on arbitrary terminal bytes' do
    screen = described_class.new(columns: 20, rows: 2)
    random = Random.new(98_765)

    100.times { screen.feed(random.bytes(random.rand(0..128))) }
  end

  it 'treats CRLF as a line break rather than a printable grapheme' do
    screen = described_class.new(columns: 20, rows: 4)

    screen.feed("command\r\noutput")

    expect(screen.lines).to eq(%w[command output])
  end

  it 'moves across existing cells at a tab stop without erasing them' do
    screen = described_class.new(columns: 20, rows: 2)
    screen.feed("abcdefghij\r\tX")

    expect(screen.to_s).to start_with('abcdefghXj')
  end

  it 'preserves extended underline and conceal styles in rendered lines' do
    screen = described_class.new(columns: 20, rows: 2)
    screen.feed("\e[4:3;58:2::1:2:3;5;8msecret")

    segment = Shellfie::Terminal::ANSIParser.new.parse(screen.render_lines.first).first
    expect(segment).to have_attributes(
      underline_style: :curly, underline_color: '#010203', blink: true, conceal: true
    )
  end

  it 'restores the primary buffer after leaving the alternate screen' do
    screen = described_class.new(columns: 20, rows: 4)
    screen.feed("primary\e[?1049halternate")

    expect(screen.to_s).to eq('alternate')

    screen.feed("\e[?1049l")
    expect(screen.to_s).to eq('primary')
  end

  it 'scrolls only inside an active scroll region' do
    screen = described_class.new(columns: 10, rows: 4)
    screen.feed("top\e[2;4r\e[4;1Hbottom\r\nnext")

    expect(screen.lines.first).to eq('top')
    expect(screen.lines.last).to eq('next')
  end

  it 'does not scroll the screen when line feed is below a restricted scroll region' do
    screen = described_class.new(columns: 4, rows: 5)
    screen.feed("1\r\n2\r\n3\r\n4\r\n5")
    screen.feed("\e[2;4r\e[5;1H\nX")

    expect(screen.lines).to eq(%w[1 2 3 4 X])
  end

  it 'applies cursor, erase, insertion, and deletion controls' do
    screen = described_class.new(columns: 8, rows: 3)

    screen.feed("abc\e[2DX\e[1@Y\e[1P")

    expect(screen.to_s).to eq('aXY')
  end

  {
    'moves up and stops at the first row' => ["\e[3;2H\e[AX\e[9AY", ['  Y', ' X']],
    'moves down and stops at the last row' => ["\e[2BX\e[9BY", ['', '', 'X', ' Y']],
    'moves right and stops at the last column' => ["\e[2CX\e[9CY", ['  X  Y']],
    'moves left and stops at the first column' => ["abcd\e[2DX\e[9DY", ['YbXd']],
    'moves to the start of a following line' => ["ab\e[2EX", ['ab', '', 'X']],
    'moves to the start of a preceding line' => ["\r\n\r\nab\e[2FX", ['X', '', 'ab']],
    'moves to an absolute column' => ["abcd\e[2GX\e[99GY", ['aXcd Y']],
    'addresses positions from one and clamps them' => ["\e[2;3HX\e[HY\e[99;99HZ", ['Y', '  X', '', '     Z']],
    'erases to the end of the line' => ["abcd\e[3G\e[K", ['ab']],
    'erases to the start of the line' => ["abcd\e[2G\e[1K", ['  cd']],
    'erases the whole line' => ["abcd\r\nef\e[2K", ['abcd']],
    'erases to the end of the display' => ["ab\r\ncd\r\nef\e[2;2H\e[J", %w[ab c]],
    'erases to the start of the display' => ["ab\r\ncd\r\nef\e[2;1H\e[1J", ['', ' d', 'ef']],
    'inserts lines at the cursor' => ["a\r\nb\r\nc\e[2;1H\e[LX", %w[a X b c]],
    'deletes lines at the cursor' => ["a\r\nb\r\nc\e[1;1H\e[2M", ['c']],
    'deletes lines only inside the scroll region' => ["a\r\nb\r\nc\r\nd\e[1;3r\e[1;1H\e[M", ['b', 'c', '', 'd']],
    'scrolls down when reversing past the top' => ["a\r\nb\e[H\eMX", %w[X a b]],
    'moves up when reversing below the top' => ["a\r\nb\eMX", %w[aX b]],
    'advances to the start of the next line' => ["ab\eEX", %w[ab X]],
    'keeps the column when indexing down' => ["ab\eDX", ['ab', '  X']],
    'restores a saved cursor' => ["a\e7bc\r\n\e8X", ['aXc']]
  }.each do |behavior, (input, expected)|
    it behavior do
      expect(described_class.new(columns: 6, rows: 4).feed(input).lines).to eq(expected)
    end
  end

  it 'drops the half of a wide character that an edit splits' do
    { "a界b\e[3G\e[@" => 'a   b', "a界b\e[3G\e[P" => 'a b', "界\e[2GX" => ' X', "界\e[1GX" => 'X' }
      .each do |input, expected|
        expect(described_class.new(columns: 6, rows: 1).feed(input).to_s).to eq(expected), input.inspect
      end
  end

  it 'shifts a wide character when inserting in front of it' do
    { "a界b\e[2G\e[@" => 'a 界b', "a界b\e[2G\e[4@" => 'a' }.each do |input, expected|
      expect(described_class.new(columns: 6, rows: 1).feed(input).to_s).to eq(expected), input.inspect
    end
  end

  it 'scrolls at the bottom of the screen' do
    screen = described_class.new(columns: 8, rows: 2)

    screen.feed("one\r\ntwo\r\nthree")

    expect(screen.lines).to eq(%w[two three])
  end

  it 'tracks wide grapheme cells without splitting them' do
    screen = described_class.new(columns: 4, rows: 2)

    screen.feed("界a\bX")

    expect(screen.to_s).to eq('界X')
  end

  it 'defers autowrap until the next printable character' do
    screen = described_class.new(columns: 5, rows: 2)

    screen.feed("abcde\rX")
    expect(screen.lines).to eq(['Xbcde'])

    screen = described_class.new(columns: 5, rows: 2)
    screen.feed('abcdeX')
    expect(screen.lines).to eq(%w[abcde X])
  end

  it 'clears both cells when erasing from inside a wide grapheme' do
    screen = described_class.new(columns: 10, rows: 2)

    screen.feed("界\e[2G\e[KX")

    expect(screen.to_s).to eq(' X')
    expect(Shellfie::Terminal::TextMetrics.cell_width(screen.to_s)).to eq(2)
  end

  it 'carries incomplete terminal controls across feed boundaries' do
    screen = described_class.new(columns: 20, rows: 2)

    screen.feed("abc\e[")
    screen.feed('2J')

    expect(screen.to_s).to eq('')
  end

  it 'discards split terminal graphics without leaking payload text' do
    screen = described_class.new(columns: 20, rows: 2)

    screen.feed("before\ePqSIX").feed("EL\e\\after")
    screen.feed("\e_Gkitty\e\\")

    expect(screen.to_s).to eq('beforeafter')
  end

  it 'can reject split terminal graphics' do
    screen = described_class.new(columns: 20, rows: 2, graphics_policy: 'error')

    screen.feed("safe\eP0;")
    expect { screen.feed('1qpayload') }.to raise_error(Shellfie::ValidationError, /Terminal graphics/)
  end

  it 'bounds incomplete terminal control buffering' do
    screen = described_class.new(columns: 20, rows: 2)
    oversized = 'x' * (described_class::MAX_PENDING_CONTROL_BYTES + 1)

    screen.feed("safe\ePq#{oversized}").feed("still payload\e").feed('\\done')

    expect(screen.to_s).to eq('safedone')
  end

  it 'bounds incomplete CSI buffering' do
    screen = described_class.new(columns: 20, rows: 2)
    oversized = '1' * (described_class::MAX_PENDING_CONTROL_BYTES + 1)

    screen.feed("safe\e[#{oversized}").feed('2').feed('Jdone')

    expect(screen.to_s).to eq('safedone')
  end

  it 'joins grapheme extensions split across feed boundaries' do
    screen = described_class.new(columns: 20, rows: 2)

    screen.feed('e').feed("\u0301")
    screen.feed(" 👨\u200d").feed('👩')

    expect(screen.to_s).to eq('é 👨‍👩')
    expect(Shellfie::Terminal::TextMetrics.graphemes(screen.to_s)).to eq(['é', ' ', '👨‍👩'])
  end

  it 'joins split Hangul clusters and preserves the column on line feed' do
    screen = described_class.new(columns: 10, rows: 3)
    screen.feed('ᄀ').feed('ᅡ')
    expect(screen.column).to eq(2)

    screen = described_class.new(columns: 10, rows: 3)
    screen.feed("ab\nX")
    expect(screen.lines).to eq(['ab', '  X'])
  end

  it 'keeps line insertion and deletion inside the scroll region' do
    screen = described_class.new(columns: 4, rows: 5)
    screen.feed("1\r\n2\r\n3\r\n4\r\n5")
    screen.feed("\e[2;4r\e[2;1H\e[2L")

    expect(screen.lines.last).to eq('5')
  end

  it 'supports saved cursor positions and display clearing' do
    screen = described_class.new(columns: 8, rows: 2)

    screen.feed("old\e[s\e[2J\e[uX")

    expect(screen.to_s).to eq('   X')
  end

  it 'keeps the gaps left by cursor movement when rendering lines' do
    screen = described_class.new(columns: 20, rows: 3)

    screen.feed("\e[1;5Hname\e[1;12Hsize")

    expect(screen.render_lines).to eq(['    name   size'])
  end

  it 'consumes charset, keypad, and private mode sequences emitted by common programs' do
    screen = described_class.new(columns: 20, rows: 2)

    screen.feed("a\e(B\e[mb\e=\e>\e[>4;2m\e[?2004h\e[2 qc")
    screen.feed("\e(").feed('Bd')

    expect(screen.render_lines).to eq(['abcd'])
  end

  it 'translates DEC line drawing characters' do
    screen = described_class.new(columns: 20, rows: 2)

    screen.feed("\e(0lqk\e(Blq \e)0\x0ex\x0fx")

    expect(screen.to_s).to eq('┌─┐lq │x')
  end

  it 'applies absolute positioning, erase, scroll, and repeat controls' do
    screen = described_class.new(columns: 10, rows: 3)
    screen.feed("abcdef\e[1G\e[3X\e[3dz\e[3b")
    expect(screen.lines).to eq(['   def', '', 'zzzz'])

    screen.feed("\e[S")
    expect(screen.lines).to eq(['', 'zzzz'])

    screen.feed("\e[2T")
    expect(screen.lines).to eq([''])
  end

  it 'moves backward and forward through tab stops' do
    screen = described_class.new(columns: 30, rows: 1)

    screen.feed("\e[2Ia\e[2Zb")

    expect(screen.to_s).to eq('        b       a')
  end

  it 'sets and clears tab stops' do
    set = "\e[3g\eH    \eH    \eH\r"
    { "#{set}a\tb\tc\td" => 'a   b   c     d', "#{set}\e[5G\e[g\ra\tb" => 'a       b', "#{set}\e[Ia\e[12G\e[2Zb" => '    b',
      "#{set}\eca\tb" => 'a       b' }.each do |input, line|
      expect(described_class.new(columns: 15, rows: 1).feed(input).to_s).to eq(line), input.inspect
    end
  end

  it 'counts rows from the top of the scroll region in origin mode' do
    screen = described_class.new(columns: 4, rows: 5).feed("\e[2;4r\e[?6ha\e[2;1Hb\e[9;1Hc\e[1dd\e7\e[?6l\e[1;1He\e8f")
    expect(screen.lines).to eq(%w[e adf b c])
    expect(screen.feed("\e[1;1Hg").lines[1]).to eq('gdf')
  end

  it 'keeps the text and the cursor on a soft reset' do
    screen = described_class.new(columns: 6, rows: 3).feed("\e[31mab\e[4h\e(0\e[?7l\e[2;3r\e[1;3H\e[!pq")
    expect(screen.render_lines).to eq(["\e[31mab\e[0mq"])
    expect(screen.feed("\e[3;1Hx\ny").lines).to eq(['', 'x', ' y'])
  end

  it 'overwrites the last column while autowrap is disabled' do
    screen = described_class.new(columns: 5, rows: 2)

    screen.feed("\e[?7labcdefg")
    expect(screen.lines).to eq(['abcdg'])

    screen.feed("\e[?7h\rabcdefg")
    expect(screen.lines).to eq(%w[abcde fg])
  end

  it 'restores colors together with a saved cursor and resets everything on RIS' do
    screen = described_class.new(columns: 10, rows: 2)
    screen.feed("\e[31m\e7\e[0mxy\e8z")
    expect(screen.render_lines).to eq(["\e[31mz\e[0my"])

    screen.feed("\ecplain")
    expect(screen.render_lines).to eq(['plain'])
  end

  it 'keeps blanks that carry a visible style' do
    screen = described_class.new(columns: 6, rows: 2)

    screen.feed("\e[7m ab \e[0m\r\n\e[44mx\e[K")

    expect(screen.render_lines).to eq(["\e[7m ab \e[0m", "\e[44mx     \e[0m"])
  end

  it 'does not turn an indexed underline color into a background color' do
    screen = described_class.new(columns: 10, rows: 1)

    screen.feed("\e[4;58;5;1mx")

    segment = Shellfie::Terminal::ANSIParser.new.parse(screen.render_lines.first).first
    expect(segment).to have_attributes(underline_color: :red, background: nil)
  end

  it 'keeps safe hyperlinks in rendered lines' do
    screen = described_class.new(columns: 10, rows: 1)

    screen.feed("\e]8;;https://example.com\e\\link\e]8;;\e\\ \e]8;;javascript:x\e\\no")

    expect(screen.render_lines).to eq(["\e]8;;https://example.com\e\\link\e]8;;\e\\ no"])
  end

  it 'keeps a link open across other OSC controls' do
    screen = described_class.new(columns: 10, rows: 1).feed("\e]8;;https://example.com\aa\e]0;title\ab")

    expect(screen.render_lines).to eq(["\e]8;;https://example.com\e\\ab\e]8;;\e\\"])
  end

  it 'clears the other half of wide cells that are partly overwritten' do
    screen = described_class.new(columns: 10, rows: 1)

    screen.feed("a界b\r界")
    expect(screen.to_s).to eq('界 b')

    screen.feed('界')
    expect(screen.to_s).to eq('界界')
  end

  it 'bounds oversized control parameters' do
    screen = described_class.new(columns: 5, rows: 2)

    screen.feed("ab\e[999999999P\e[999999999@\e[999999999b\e[999999999S")

    expect(screen.lines).to eq([''])
  end

  # Each entry lists the input chunks, the resulting lines, and the resulting cursor row and column.
  {
    'returns to the primary screen state on reset' => [["\e[?1049hX\ecab\e[?1049l"], ['ab'], [0, 2]],
    'forgets a pending wrap on reset' => [["abcdef\ecX"], ['X'], [0, 1]],
    'forgets the repeatable character on reset' => [["a\ec\e[3b"], [''], [0, 0]],
    'forgets the saved cursor on reset' => [["\e[3;3H\e7\ec\e8X"], ['X'], [0, 1]],
    'cancels a pending wrap when restoring the cursor' => [["ab\e7cdef\e8X"], ['abXdef'], [0, 3]],
    'restores the saved character set every time' => [["\e(0\e7\e8\e(Bq\e8q"], ['─'], [0, 1]],
    'ignores controls with intermediate characters' => [["abc\e[1G\e[2 P"], ['abc'], [0, 0]],
    'ignores controls with unknown prefixes' => [["abc\e[1G\e[>2P\e[?2P"], ['abc'], [0, 0]],
    'cancels a pending wrap on cursor movement' => [["abcdef\e[DX"], ['abcdXf'], [0, 5]],
    'stops backspace at the first column' => [["a\b\bX"], ['X'], [0, 1]],
    'stops tabs at the last column' => [["\tX"], ['     X'], [0, 5]],
    'treats malformed parameters as omitted' => [["ab\e[1:2J"], ['ab'], [0, 2]],
    'erases with selective erase' => [["abc\e[?2J"], [''], [0, 3]],
    'ignores highlight tracking requests' => [["a\e[1;2T"], ['a'], [0, 1]],
    'moves one line down to the first column' => [["a\e[EX"], %w[a X], [1, 1]],
    'stops at the last row when moving down' => [["a\e[9EX"], ['a', '', '', 'X'], [3, 1]],
    'stops at the first row when moving up' => [["\r\na\e[9FX"], %w[X a], [0, 1]],
    'stops absolute rows at the last row' => [["\e[2da\e[9d"], ['', 'a'], [3, 1]],
    'stops backward tabs at the first column' => [["\e[3G\e[5Z"], [''], [0, 0]],
    'repeats only the last character' => [["ab\e[2b"], ['abbb'], [0, 4]],
    'repeats a non-ASCII character' => [["é\e[2b"], ['ééé'], [0, 3]],
    'wraps text that starts in the middle of a line' => [["ab\e[mcdefgh"], %w[abcdef gh], [1, 2]],
    'drops combining marks without a base character' => [["abcdef\r\u0301X"], ['Xbcdef'], [0, 1]],
    'wraps before a non-ASCII character' => [['abcdefé'], %w[abcdef é], [1, 1]],
    'wraps after a non-ASCII character in the last column' => [['abcdeéX'], %w[abcdeé X], [1, 1]],
    'wraps a wide character that does not fit' => [['abcde界'], %w[abcde 界], [1, 2]],
    'keeps a wide character that fits exactly' => [['abcd界'], ['abcd界'], [0, 5]],
    'pulls a wide character back while autowrap is off' => [["\e[?7labcde界"], ['abcd界'], [0, 5]],
    'overwrites half of a wide character with a non-ASCII one' => [["界\e[2Gé"], [' é'], [0, 2]],
    'widens a character when an emoji selector follows' => [['❤', "\ufe0f", 'X'], ['❤️X'], [0, 3]],
    'widens a character over half of a wide one' => [["a日\e[1G❤", "\ufe0f", 'X'], ['❤️X'], [0, 3]],
    'wraps after a character widened at the edge' => [['abcd❤', "\ufe0f", 'X'], ['abcd❤️', 'X'], [1, 1]],
    'keeps the wrap of a character widened in the last column' => [['abcde❤', "\ufe0f", 'X'], ['abcde❤️', 'X'], [1, 1]],
    'cancels a pending wrap on line feed' => [["abcdef\nX"], ['abcdef', '     X'], [1, 5]],
    'keeps the column when scrolling' => [["\e[4;1Hab\nX"], ['', '', 'ab', '  X'], [3, 3]],
    'returns to the first column when wrapping at the bottom' => [["\e[4;1Habcdefg"], ['', '', 'abcdef', 'g'], [3, 1]],
    'returns to the first column below the scroll region' => [["\e[1;2r\e[4;1Hab\eEX"], ['', '', '', 'Xb'], [3, 1]],
    'keeps the column below the scroll region' => [["\e[1;2r\e[4;1Hab\nX"], ['', '', '', 'abX'], [3, 3]],
    'cancels a pending wrap on reverse index' => [["\r\nabcdef\eMX"], ['     X', 'abcdef'], [0, 5]],
    'moves up one row on reverse index' => [["\n\n\n\eMX"], ['', '', 'X'], [2, 1]],
    'stops reverse index above the scroll region' => [["\e[2;3r\e[H\eMX"], ['X'], [0, 1]],
    'starts a scroll region at the first row by default' => [["1\r\n2\r\n3\r\n4\e[;3r\e[3;1H\nX"], %w[2 3 X 4], [2, 1]],
    'moves home when setting a scroll region' => [["\r\nab\e[1;3rX"], %w[X ab], [0, 1]],
    'ignores a reversed scroll region' => [["a\r\nb\e[3;2rX"], %w[a bX], [1, 2]],
    'ignores a single-row scroll region' => [["a\r\nb\e[2;2rX"], %w[a bX], [1, 2]],
    'ignores a scroll region taller than the screen' => [["a\r\nb\e[1;5rX"], %w[a bX], [1, 2]],
    'ignores a repeated switch to the alternate screen' => [["main\e[?1049halt\e[?1049h\e[?1049l"], ['main'], [0, 4]],
    'ignores leaving an inactive alternate screen' => [["ab\e[?1049lX"], ['abX'], [0, 3]],
    'does not wrap on entering the alternate screen' => [["abcdef\e[?1049hX"], ['X'], [0, 1]],
    'restores a pending wrap with the primary screen' => [["abcdef\e[?1049hX\e[?1049lY"], %w[abcdef Y], [1, 1]],
    'uses the whole alternate screen for scrolling' => [["\e[1;2r\e[?1049h\e[2;1Ha\nb\e[4;1Hc\nd"], ['a', ' b', 'c', ' d'], [3, 2]],
    'keeps rows below when erasing to the start of the display' => [["\e[4;1Hz\e[2;1H\e[1J"], ['', '', '', 'z'], [1, 0]],
    'keeps the display when only its history is erased' => [["ab\e[3J"], ['ab'], [0, 2]],
    'inserts text while insert mode is on' => [["abcd\e[1;2H\e[4hX日\e[4l!"], ['aX日!c'], [0, 5]],
    'keeps the last column when erasing to the start of the line' => [["abcdef\e[2G\e[1K"], ['  cdef'], [0, 1]],
    'deletes a wide character next to another one' => [["界界\e[3G\e[PX"], ['界X'], [0, 3]],
    'does not insert lines below the scroll region' => [["1\r\n2\r\n3\r\n4\e[2;3r\e[4;1H\e[LX"], %w[1 2 3 X], [3, 1]],
    'does not delete lines below the scroll region' => [["1\r\n2\r\n3\r\n4\e[2;3r\e[4;1H\e[MX"], %w[1 2 3 X], [3, 1]],
    'inserts no more lines than the scroll region holds' => [["1\r\n2\r\n3\r\n4\e[2;3r\e[2;1H\e[9L"], ['1', '', '', '4'], [1, 0]],
    'deletes no more lines than the scroll region holds' => [["1\r\n2\r\n3\r\n4\e[2;3r\e[2;1H\e[9M"], ['1', '', '', '4'], [1, 0]],
    'keeps text before a split control sequence' => [["abc\e[", '1GX'], ['Xbc'], [0, 1]],
    'joins a split two-byte escape' => [["ab\e", "7cd\e8X"], ['abXd'], [0, 3]],
    'joins a split character set selection' => [["ab\e(", '0q'], ['ab─'], [0, 3]]
  }.each do |behavior, (chunks, lines, cursor)|
    it behavior do
      screen = described_class.new(columns: 6, rows: 4)
      chunks.each { |chunk| screen.feed(chunk) }

      expect(screen.lines).to eq(lines)
      expect([screen.row, screen.column]).to eq(cursor)
    end
  end

  it 'moves between tab stops every eight columns' do
    { "abc\t" => 8, "\e[10G\t" => 16, "\e[18G\t" => 19, "\e[10G\e[I" => 16, "\e[3I" => 19, "\e[17G\e[Z" => 8,
      "\e[010G" => 9 }.each do |input, column|
      expect(described_class.new(columns: 20, rows: 1).feed(input).column).to eq(column), input.inspect
    end
  end

  it 'clamps columns on a screen taller than it is wide' do
    { "\e[6G" => [0, 2], "\e[6d" => [5, 0], "\e[6E" => [5, 0] }.each do |input, cursor|
      screen = described_class.new(columns: 3, rows: 6).feed(input)
      expect([screen.row, screen.column]).to eq(cursor), input.inspect
    end
  end

  it 'supports every alternate screen mode' do
    [47, 1047, 1049].each do |mode|
      screen = described_class.new(columns: 6, rows: 2).feed("main\e[?#{mode}halt")
      expect(screen.lines).to eq(['alt'])
      expect(screen.feed("\e[?#{mode}l").lines).to eq(['main'])
    end
  end

  it 'reproduces every text style in rendered lines' do
    ['1', '2', '3', '4', '21', '4:3', '4:4', '4:5', '5', '8', '7', '9', '53', '31', '94', '42', '103',
     '38;2;1;171;255', '48;2;1;171;255', '1;2;3;4;5;8;7;9;53;31;42'].each do |codes|
      expect(described_class.new(columns: 6, rows: 1).feed("\e[#{codes}mx").render_lines).to eq(["\e[#{codes}mx\e[0m"])
    end
    expect(described_class.new(columns: 6, rows: 1).feed("\e[?7mx").render_lines).to eq(['x'])
    expect(described_class.new(columns: 6, rows: 1).render_lines).to eq([''])
  end

  it 'fills cells freed by deletion with the current background' do
    screen = described_class.new(columns: 4, rows: 1).feed("\e[44mab\e[1G\e[P")

    expect(screen.render_lines).to eq(["\e[44mb\e[0m  \e[44m \e[0m"])
  end

  it 'resumes after each discarded control string' do
    screen = described_class.new(columns: 20, rows: 1)
    oversized = 'x' * (described_class::MAX_PENDING_CONTROL_BYTES + 1)

    screen.feed("a\ePq#{oversized}").feed("x\e\\b").feed("\ePq#{oversized}").feed('y').feed("\e\\c")
    expect(screen.to_s).to eq('abc')

    screen.feed("\e]0;#{oversized}").feed("t\ad\e\\")
    expect(screen.to_s).to eq('abcd')
  end

  it 'applies 8-bit control characters' do
    screen = described_class.new(columns: 10, rows: 3).feed("ab\u0085cd\u009b3;4Hx\u009d0;title\u009cy")

    expect(screen.lines).to eq(['ab', 'cd', '   xy'])
  end
end
