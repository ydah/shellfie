# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/rendering/font_resolver'

RSpec.describe Shellfie::Rendering::FontResolver do
  subject(:resolver) { described_class.new(-> { 'magick' }) }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      described_class.instance_variable_get(:@font_names).clear
      example.run
    ensure
      described_class.instance_variable_get(:@font_names).clear
    end
  end

  before do
    @installed = {}
    @fonts = {}
    allow(described_class).to receive(:available_fonts).with('magick') { @installed }
    allow(described_class).to receive(:font_file) { |path| @fonts[path] }
    allow(described_class).to receive(:installed_files).and_return([])
    allow(described_class).to receive(:font_files_in).and_return([])
    stub_const("#{described_class}::FONT_FILES", {})
    stub_const("#{described_class}::GLYPH_FALLBACK_FILES", [])
    stub_const("#{described_class}::EMOJI_FILES", [])
  end

  def font(name, covers: '', color: false, bitmap: 'glyph.png')
    path = File.join(@dir, name)
    File.write(path, name)
    @fonts[path] = instance_double(Shellfie::Rendering::FontFile, path: path, color?: color, bitmap_path: bitmap)
    allow(@fonts[path]).to receive(:covers?) { |grapheme| covers.include?(grapheme) }
    path
  end

  it 'prefers configured families, then common monospace fonts' do
    config = { family: 'Mine', italic_family: 'Mine Slanted', fallback_family: 'Other', emoji_family: 'Emoji' }
    order = ['Mine', 'Other', 'Emoji', 'Menlo', 'DejaVu-Sans-Mono', 'Consolas', 'Courier']

    order.each_index do |index|
      @installed = order.drop(index).to_h { |name| [name, nil] }
      described_class.instance_variable_get(:@font_names).clear
      expect(resolver.resolve(config, italic: false)).to eq(order[index])
      expect(resolver.resolve(config, italic: true)).to eq(order[index])
    end
    @installed = { 'Mine' => nil, 'Mine Italic' => nil }
    expect(resolver.resolve(config, italic: true)).to eq('Mine Italic')
    @installed = { **@installed, 'Mine Slanted' => nil }
    expect(resolver.resolve(config, italic: true)).to eq('Mine Slanted')
    expect(resolver.resolve(config, italic: false)).to eq('Mine')
    @installed = {}
    described_class.instance_variable_get(:@font_names).clear
    expect(resolver.resolve(config, italic: false)).to be_nil
  end

  it 'finds families whose fonts have other names in the list of ImageMagick or as files' do
    @installed = { 'Listed-Mono-Regular' => nil, 'Listed-Mono-Bold' => nil }
    files = ['/f/FileMono-Bold.ttf', '/f/FileMono-Regular.ttf', '/f/FileMono-Italic.ttf', '/f/Wide[wght].ttf']
    allow(described_class).to receive(:installed_files).and_return(files)

    { 'Listed Mono' => 'Listed-Mono-Regular', 'File Mono' => files[1], 'FileMono-Bold' => files[0], 'wide' => files[3] }.each do |family, font|
      expect(resolver.resolve({ family: family }, italic: false)).to eq(font)
      expect(resolver).not_to be_unknown(family)
    end
    expect(resolver.resolve({ family: 'File Mono' }, italic: true)).to eq(files[2])
    expect(resolver.resolve({ family: 'Absent', fallback_family: 'Wide' }, italic: false)).to eq(files[3])
    expect(resolver).to be_unknown('Absent')
  end

  it 'uses the first installed file of families that have several, such as SF Mono' do
    regular = font('Regular.otf')
    variable = font('Variable.ttf')
    bold = font('Bold.otf')
    resolve = lambda do |*files|
      stub_const("#{described_class}::FONT_FILES", { 'Mine' => files, 'Mine Bold' => bold })
      [resolver.resolve({ family: 'Mine' }, italic: false), described_class.new(-> { 'magick' }).resolve_bold({ family: 'Mine' }, italic: false)]
    end

    expect(resolve.call(regular, variable)).to eq([regular, bold])
    expect(resolve.call(File.join(@dir, 'absent.otf'), variable)).to eq([variable, bold])
  end

  it 'finds the bold fonts of the family in use' do
    bold = font('Mine-Bold.ttf')
    oblique = font('Mine-BoldOblique.ttf')
    other = font('Other-Bold.ttf')
    allow(described_class).to receive(:installed_files).and_return([bold, oblique, other])
    find = lambda do |config, italic: false|
      described_class.instance_variable_get(:@font_names).clear
      described_class.new(-> { 'magick' }).resolve_bold(config, italic: italic)
    end

    @installed = { 'Mine' => nil, 'Plain' => nil }
    expect(find.call({ family: 'Mine' })).to eq(bold)
    expect(find.call({ family: 'Mine' }, italic: true)).to eq(oblique)
    expect(find.call({ family: 'Absent', fallback_family: 'Mine' })).to eq(bold)
    # Bold text stays in the family of the other text.
    expect(find.call({ family: 'Plain', fallback_family: 'Mine' })).to be_nil
    @installed = { 'Other' => nil }
    expect(find.call({ family: 'Other' }, italic: true)).to be_nil
    expect(resolver.details({ family: 'Other' })[:bold]).to eq(name: other, sha256: Digest::SHA256.hexdigest('Other-Bold.ttf'))
  end

  it 'reports the fonts in use with a digest of their files' do
    stub_const("#{described_class}::FONT_FILES", { 'Mine' => font('mine.ttf') })

    expect(resolver.details({ family: 'Mine' })).to eq(
      regular: { name: File.join(@dir, 'mine.ttf'), sha256: Digest::SHA256.hexdigest('mine.ttf') },
      italic: { name: File.join(@dir, 'mine.ttf'), sha256: Digest::SHA256.hexdigest('mine.ttf') }
    )
    @installed = { 'Named' => nil }
    expect(resolver.details({ family: 'Named' })[:regular]).to eq(name: 'Named', sha256: nil)
  end

  it 'finds the file of a font by path or name' do
    path = font('mine.ttf')
    @installed = { 'Mine' => path, 'Bitmap' => nil }

    expect(resolver.file_for(path)).to be(@fonts[path])
    expect(resolver.file_for('Mine')).to be(@fonts[path])
    expect([resolver.file_for('Bitmap'), resolver.file_for('Missing'), resolver.file_for(nil)]).to eq([nil, nil, nil])
  end

  it 'draws other characters with the first font that has them' do
    primary = font('primary.ttf', covers: 'aé')
    fallback = font('fallback.ttf', covers: '界')
    system = font('system.ttf', covers: '界한')
    installed = font('installed.ttf', covers: '界한ก')
    stub_const("#{described_class}::GLYPH_FALLBACK_FILES", [File.join(@dir, 'absent.ttf'), system])
    @installed = { 'Fallback' => fallback, 'Installed' => installed, 'Nameless' => nil }
    config = { fallback_family: 'Fallback' }

    expect(%w[a é 界 한 ก ☃].map { |character| resolver.glyph_font(character, primary, config)&.path })
      .to eq([nil, nil, fallback, system, installed, nil])
    expect(resolver.glyph_font('界', 'Missing', config)).to be_nil
    expect(resolver.glyph_font('界', primary, {})&.path).to eq(fallback)
  end

  it 'searches the fonts that people install, and reports characters that none of them has once' do
    primary = font('primary.ttf', covers: 'a')
    FileUtils.mkdir_p(File.join(@dir, 'Library/Fonts/nested'))
    decor = font('Library/Fonts/Decor-Regular.ttf', covers: "☃界\ue0a0\ue0ff")
    bold, regular = %w[IconsMono-Bold.ttf nested/IconsMono-Regular.otf].map { |name| font("Library/Fonts/#{name}", covers: "☃\ue0a0") }
    described_class.instance_variable_set(:@installed_files, nil)
    allow(described_class).to receive(:installed_files).and_call_original
    allow(described_class).to receive(:font_files_in).and_call_original
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('HOME', nil).and_return(@dir)
    described_class.take_missing

    expect(described_class.installed_files.first(2)).to eq([regular, bold])
    expect(["☃", "\ue0a0", '界', "\ue0ff", "\u{10ffff}"].map { |character| resolver.glyph_font(character, primary, {})&.path })
      .to eq([regular, regular, decor, nil, nil])
    expect(described_class.take_missing).to eq(["\ue0ff", "\u{10ffff}"])
    described_class.new(-> { 'magick' }).glyph_font("\ue0ff", primary, {})
    expect(described_class.take_missing).to eq([])
  ensure
    described_class.instance_variable_set(:@installed_files, nil)
  end

  it 'draws emoji with a color font even when the primary font has them' do
    primary = font('primary.ttf', covers: '😀❤')
    empty = font('empty.ttf', covers: '😀', color: true, bitmap: nil)
    emoji = font('emoji.ttf', covers: '😀', color: true)
    stub_const("#{described_class}::EMOJI_FILES", [empty, emoji])

    expect(resolver.glyph_font('😀', primary, {})&.path).to eq(emoji)
    expect(resolver.glyph_font('❤', primary, {})).to be_nil
    own = font('own.ttf', covers: '😀')
    expect(described_class.new(-> { 'magick' }).glyph_font('😀', primary, { emoji_family: own })&.path).to eq(own)
  end
end
