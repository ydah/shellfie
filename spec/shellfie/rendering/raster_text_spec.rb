# frozen_string_literal: true

require 'spec_helper'
require 'mini_magick'
require 'tmpdir'
require 'shellfie/dependency_checker'
require 'shellfie/rendering/chrome_cache'

RSpec.describe 'raster text and layers', :integration do
  before { skip 'ImageMagick is not available' unless Shellfie::DependencyChecker.imagemagick_available? }

  def config(output, window: {}, **options)
    Shellfie::Config.new(
      headless: true, window: { width: 800, padding: 0, exact_size: true }.merge(window), font: { size: 20, line_height: 2.0 },
      colors: { background: '#000000', foreground: '#ffffff', border: '#000000' },
      lines: Array(output).map { |text| Shellfie::Line.new(output: text) }, **options
    )
  end

  def pixels(config, cache: nil, channels: 'RGB', **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.png')
      Shellfie::Renderer.new(config, chrome_cache: cache).render(path, shadow: false, **options)
      MiniMagick::Image.open(path).get_pixels(channels)
    end
  end

  # The columns, or rows, that contain anything but the black background. A cell is 12 pixels wide.
  def lit_columns(rows)
    rows.transpose.each_index.select { |x| rows.any? { |row| row[x].max > 60 } }
  end

  def lit_rows(rows)
    rows.each_index.select { |y| rows[y].any? { |pixel| pixel.max > 60 } }
  end

  it 'draws several frames at once exactly like single frames' do
    screens = [
      ['same', "\e[31mred\e[0m 日本"], ['same', "\e[1mbold\e[0m"], ['same'], ["\e[4mother\e[0m", '%d \\ &amp;'], []
    ].map { |output| config(output, window: { height: 90 }) }
    taller = config('taller', window: { height: 120 })
    selected = config('x', window: { height: 90 }).then do |base|
      Shellfie::Config.new(base.to_h.merge(lines: [Shellfie::Line.new(output: 'x', selected: true)]))
    end
    cache = Shellfie::Rendering::ChromeCache.new

    { screens => 262_144, [*screens, taller] => 262_144, [selected, *screens] => 262_144, screens.first(2) => 100 }
      .each do |configs, limit|
      stub_const('Shellfie::Rendering::RasterPainter::MAX_COMMAND_BYTES', limit)
      renderers = configs.map { |frame| Shellfie::Renderer.new(frame, chrome_cache: cache) }
      single = configs.map { |frame| pixels(frame, cache: cache) }
      Dir.mktmpdir do |dir|
        paths = Array.new(configs.size) { |index| File.join(dir, "#{index}.png") }
        renderers.first.render_layouts(renderers.map { |renderer| renderer.layout(shadow: false) }, paths)
        expect(paths.map { |path| MiniMagick::Image.open(path).get_pixels('RGB') }).to eq(single)
      end
    end
  ensure
    cache&.cleanup
  end

  it 'writes 8-bit files although shadows are more precise' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.png')
      Shellfie::Renderer.new(Shellfie::Config.new(lines: [Shellfie::Line.new(output: 'a')])).render(path)
      expect(File.binread(path, 1, 24).ord).to eq(8)
    end
  end

  it 'draws Powerline separators from edge to edge' do
    rows = pixels(config("\e[42m \e[0;32m\ue0b0\e[31m\ue0b2\e[41m ", window: { width: 120, height: 40 }))
    colors = { green: rows[20][3], red: rows[20][40], background: rows[1].last }
    names = lambda do |row|
      rows[row].first(48).filter_map do |pixel|
        colors.key(colors.values.find { |color| color.zip(pixel).all? { |left, right| (left - right).abs < 5 } })
      end
    end
    expect(names.call(1).chunk_while { |left, right| left == right }.map(&:first)).to eq(%i[green background red])
    expect(names.call(20).tally).to match(green: be_between(22, 24), red: be_between(22, 24))
    expect(names.call(10).tally).to match(green: be_between(16, 19), red: be_between(16, 19), background: be_between(9, 13))
  end

  it 'marks neighbouring selected lines without a seam' do
    base = config('', window: { width: 120, height: 80 })
    lines = [Shellfie::Line.new(output: ' ', selected: true), Shellfie::Line.new(output: ' ', selected: true), Shellfie::Line.new(output: ' ')]
    rows = pixels(Shellfie::Config.new(base.to_h.merge(lines: lines)))
    height = rows.index { |row| row[60] != rows[1][60] }
    expect(rows[1][60]).not_to eq(rows.last[60])
    expect(height % 2).to eq(0)
    expect(rows.first(height).flatten(1).uniq.size).to eq(1)
  end

  it 'leaves out text settings that have not changed' do
    command = Shellfie::Rendering::ImageMagickCommandBuilder.convert
    command.fill('red').kerning(0).fill('red').kerning('0').fill('blue').fill('red')
    expect(command.args).to eq(%w[-fill red -kerning 0 -fill blue -fill red])
  end

  it 'draws text that is too long for one command in several runs' do
    text = Array.new(9) { |index| "\e[3#{index % 7}m日本語 #{index}\e[0m \e[44mかな─\e[0m" }
    base = config(text, window: { width: 400, height: 400 })
    selected = Shellfie::Config.new(base.to_h.merge(lines: [Shellfie::Line.new(output: text.join("\n"), selected: true)]))
    [base, selected].each do |subject|
      whole = pixels(subject)
      stub_const('Shellfie::Rendering::RasterPainter::MAX_COMMAND_BYTES', 1_000)
      cache = Shellfie::Rendering::ChromeCache.new
      [nil, cache].each do |chrome|
        split = pixels(subject, cache: chrome)
        expect(split.flatten.zip(whole.flatten).map { |left, right| (left - right).abs }.max).to be <= 1
      end
      cache.cleanup
      stub_const('Shellfie::Rendering::RasterPainter::MAX_COMMAND_BYTES', 262_144)
    end
  end

  it 'draws hundreds of lines of Japanese text' do
    long = config(['漢字かな' * 16] * 200, window: { height: 2_000 }, font: { size: 10, line_height: 1.0 })
    expect(lit_rows(pixels(long)).last).to be > 1_980
  end

  it 'keeps long text and text after spaces on the cell grid' do
    long = lit_columns(pixels(config('M' * 60)))
    expect(long.min).to be_between(0, 3)
    expect(long.max).to be_between((59 * 12) + 6, (60 * 12) + 1)

    indented = lit_columns(pixels(config("#{' ' * 59}M")))
    expect(indented.min).to be_between((59 * 12) - 1, (59 * 12) + 4)
    expect(indented.max).to be_within(1).of(long.max)
    expect(lit_columns(pixels(config("  \e[1m  \e[0m    ")))).to eq([])
  end

  it 'keeps long Japanese text on the cell grid' do
    [13, 14, 17, 20].each do |size|
      last = lambda do |text|
        columns = lit_columns(pixels(config(text, window: { width: 760 }, font: { size: size })))
        columns.select { |column| column >= (58 * size * 0.6) - 1 }.minmax
      end
      last.call('漢' * 30).zip(last.call("#{' ' * 58}漢")).each { |joined, alone| expect(joined).to be_within(1).of(alone) }
    end
  end

  it 'places text after wide and combined characters on its own cell' do
    { '日本' => 4, 'éé' => 2, "e\u0301" => 1, "\u{1f600}" => 2, "\u{1f1ef}\u{1f1f5}a" => 3 }.each do |text, cells|
      columns = lit_columns(pixels(config("#{text}\e[8m \e[0mM")).map { |row| row[((cells + 1) * 12)..] })
      expect(columns.min).to be_between(0, 3), text
      expect(columns.max).to be_between(6, 13), text
    end
  end

  it 'joins box and block characters across cells, lines, and colors' do
    bar = pixels(config(['████', "██\e[31m██"], window: { width: 120, height: 80 }))
    expect(lit_columns(bar)).to eq((0..47).to_a)
    expect(lit_rows(bar)).to eq((0..79).to_a)
    expect(bar.first(40).flat_map { |row| row.first(48).map(&:min) }.min).to be > 250

    # Rounded corners and lines continue each other.
    box = pixels(config(["╭─\e[31m─╮", '│  │', '╰──╯'], window: { width: 120, height: 120 }))
    expect(lit_columns(box.first(60))).to eq((5..41).to_a)
    expect(box[28..90].map { |row| row.each_index.select { |x| row[x].max > 60 } }.uniq).to eq([[5, 41]])

    # Translucent lines do not get brighter where they meet, and shades differ only in brightness.
    cross = pixels(config("\e[2m┼", window: { width: 120, height: 40 })).flatten(1).map(&:max).select { |value| value > 5 }
    expect(cross.max - cross.min).to be < 5
    shades = pixels(config('░▒▓', window: { width: 120, height: 40 })).first.values_at(3, 15, 27).map(&:first)
    expect(shades).to match([be_within(3).of(64), be_within(3).of(128), be_within(3).of(191)])
  end

  it 'keeps text on the grid when cells are not whole pixels' do
    { 14 => 8.4, 17 => 10.2 }.each do |size, cell|
      columns = lambda do |output|
        base = config(output)
        lit_columns(pixels(Shellfie::Config.new(base.to_h.merge(lines: base.lines, font: { size: size, line_height: 2.0 }))))
      end
      expect(columns.call('M' * 75).max).to be_within(3).of(75 * cell)
      expect(columns.call("#{' ' * 74}M").minmax).to match([be_within(2).of(74 * cell), be_within(3).of(75 * cell)])
    end
  end

  it 'draws wide characters on the baseline inside their two cells' do
    image = pixels(config("  \u65e5"))
    skip 'No font with Japanese is installed' if lit_columns(image).empty?

    expect(lit_columns(image).minmax).to match([be_between(24, 31), be_between(38, 49)])
    expect(lit_rows(image).minmax).to match([be_between(0, 9), be_between(17, 26)])
  end

  it 'draws underlines in proportion to the font' do
    lines = ["\e[4m", "\e[4:2m", "\e[4:4m", "\e[4:5m"].map { |style| "#{style}#{' ' * 30}\e[0m" }
    base = config(lines)
    image = pixels(Shellfie::Config.new(base.to_h.merge(lines: base.lines, font: { size: 40, line_height: 2.0 })))
    rows = lines.each_index.map { |index| image[index * 80, 80] }

    # Lines are 4 pixels thick, 8 pixels apart when doubled, and end with the text.
    expect(lit_rows(rows[0])).to all(be_between(43, 47)).and(have_attributes(size: be_between(4, 5)))
    expect(lit_rows(rows[1])).to all(be_between(43, 55)).and(have_attributes(size: be_between(8, 10)))
    expect(lit_columns(rows[0]).max).to be_within(1).of(720)
    periods = rows.last(2).map do |row|
      starts = row[45].map { |pixel| pixel.max > 127 }.each_cons(2).each_with_index.filter_map { |(left, right), x| x if !left && right }
      starts.each_cons(2).map { |left, right| right - left }.uniq
    end
    expect(periods).to eq([[12], [20]])
  end

  it 'draws curly underlines as waves and keeps other lines straight' do
    base = config(["\e[4:3;9m#{' ' * 30}\e[0m"])
    image = pixels(Shellfie::Config.new(base.to_h.merge(lines: base.lines, font: { size: 40, line_height: 2.0 })))
    strike, wave = image[10, 25], image[40, 30]
    middle = ->(rows, x) { (lit = rows.each_index.select { |y| rows[y][x].max > 127 }).sum.fdiv(lit.size) }

    expect((10..700).step(5).map { |x| middle.call(strike, x) }.minmax.reduce(:-).abs).to be < 1
    expect(lit_rows(strike).size).to be_between(4, 5)
    expect((10..700).map { |x| middle.call(wave, x) }.minmax.reduce(:-).abs).to be_between(5, 9)
    expect(lit_columns(wave).max).to be_within(2).of(720)
  end

  it 'draws window icons of ten pixels around the button centers' do
    framed = Shellfie::Config.new(
      theme: 'windows', title: '', window: { width: 400, exact_size: true }, lines: [Shellfie::Line.new(output: ' ')],
      colors: { background: '#000000', title_bar: '#000000', title_bar_border: '#000000', border: '#000000', title_text: '#ffffff' }
    )
    [1, 2].each do |scale|
      bar = pixels(framed, scale: scale)[(2 * scale)...(29 * scale)]
      [285, 331, 377].each_with_index do |center, index|
        icon = bar.map { |row| row[((center - 20) * scale)..((center + 20) * scale)] }
        expect(lit_columns(icon).minmax).to match([be_within(scale).of(15 * scale), be_within(scale).of(25 * scale)])
        rows = index.zero? ? [14, 14] : [9, 19]
        expect(lit_rows(icon).minmax).to match(rows.map { |y| be_within(scale).of(y * scale) })
      end
    end
  end

  it 'draws color emoji inside their two cells' do
    renderer = Shellfie::Renderer.new(config('x'))
    font = renderer.font_resolver.glyph_font("\u{1f600}", nil, renderer.theme.font)
    skip 'No color emoji font is installed' unless font&.color?

    image = pixels(config("  \u{1f600}"))
    columns = lit_columns(image)
    expect([columns.min, columns.max]).to match([be_between(24, 28), be_between(43, 48)])
    expect(lit_rows(image)).to all(be_between(0, 30))
    expect(image.flatten(1).any? { |red, _, blue| red - blue > 100 }).to be(true)
  end

  it 'draws bold text heavier and italic text slanted' do
    ink = ->(output) { pixels(config(output)).flatten.sum }
    expect(ink.call("\e[1mMMMM")).to be > ink.call('MMMM') * 1.05

    lean = lambda do |output|
      image = pixels(config(output))
      rows = lit_rows(image)
      center = ->(y) { lit_columns([image[y]]).then { |columns| columns.sum / columns.size.to_f } }
      center.call(rows.first + 2) - center.call(rows.last - 2)
    end
    expect(lean.call('|')).to be_within(0.5).of(0)
    expect(lean.call("\e[3m|")).to be > 1.5
  end

  it 'draws titles, buttons, and borders in proportion to the scale' do
    %w[macos ubuntu windows].each do |theme|
      framed = Shellfie::Config.new(
        theme: theme, title: 'MMMM', window: { width: 400, exact_size: true }, lines: [Shellfie::Line.new(output: ' ')],
        colors: { background: '#000000', title_bar: '#000000', title_bar_border: '#000000', border: '#0000ff', title_text: '#ff0000' }
      )
      small, large = [1, 2].map { |scale| pixels(framed, scale: scale) }
      expect([large.first.size, large.size]).to match([800, be_within(1).of(small.size * 2)])

      bar = ->(image, scale) { image[(4 * scale)...(28 * scale)].map { |row| row[(4 * scale)...(-4 * scale)] } }
      [[small, 1], [large, 2]].map { |image, scale| lit_columns(bar.call(image, scale)).minmax.map { |x| x / scale.to_f } }
                              .transpose.each { |one, two| expect(two).to be_within(2).of(one) }

    end
  end

  it 'draws borders as thick as the scale' do
    framed = config(' ', window: { width: 200, exact_size: false, margin: 10 }, headless: false)
    framed = Shellfie::Config.new(framed.to_h.merge(lines: framed.lines, colors: { background: '#000000', border: '#0000ff' }))
    borders = [1, 2, 3].map do |scale|
      image = pixels(framed, scale: scale)
      image[image.size * 3 / 4].first(100).sum(&:last) / 255.0
    end
    expect(borders).to match([1, 2, 3].map { |width| be_within(0.6).of(width) })
  end

  it 'centers titles in the window' do
    framed = Shellfie::Config.new(
      theme: 'macos', title: 'MMMM', window: { width: 400, exact_size: true }, lines: [Shellfie::Line.new(output: ' ')],
      colors: { title_bar: '#000000', title_bar_border: '#000000', title_text: '#0000ff', border: '#000000' }
    )
    image = pixels(framed)
    title = image[4...28].map { |row| row.each_index.map { |x| x.between?(80, 390) && row[x][2] > 150 ? [255] : [0] } }
    expect(lit_columns(title).minmax.sum / 2.0).to be_within(4).of(200)
    expect(lit_rows(title).minmax.sum / 2.0).to be_within(4).of(12)
  end

  it 'draws the same image with and without the chrome cache' do
    text = ["\e[31mone", "\e[42mtwo", 'three']
    cache = Shellfie::Rendering::ChromeCache.new
    [{}, { visible_lines: 2, scroll_offset: 0.5 }, { trim: true }, { background_gradient: %w[#ff0000 #0000ff], margin: 9 }]
      .zip([false, true, true, false]) do |window, transparent|
      options = { transparent: transparent, channels: 'RGBA' }
      drawn = config(text, window: { width: 200, padding: 12, exact_size: false }.merge(window), theme: 'ubuntu')
      expected = pixels(drawn, **options)
      # The second image takes its window from the cache.
      2.times do
        difference = pixels(drawn, cache: cache, **options).flatten.zip(expected.flatten).map { |left, right| (left - right).abs }.max
        # Storing the window with 8 bits per channel rounds gradients.
        expect(difference).to be <= 1, "#{window} #{difference}"
      end
    end
  ensure
    cache&.cleanup
  end

  it 'lets the background through translucent windows' do
    image = pixels(config(' ', window: { opacity: 0.5 }), transparent: true, channels: 'RGBA')
    expect(image[20][400].last).to be_within(2).of(128)
  end
end
