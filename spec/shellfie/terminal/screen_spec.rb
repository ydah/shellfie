# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/terminal/screen'

RSpec.describe Shellfie::Terminal::Screen do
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
end
