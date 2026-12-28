# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/rendering/font_resolver'

RSpec.describe Shellfie::Rendering::FontResolver do
  subject(:resolver) { described_class.new(-> { 'magick' }) }

  around { |example| Dir.mktmpdir { |dir| (@dir = dir) && example.run } }

  before do
    @installed = {}
    @fonts = {}
    allow(described_class).to receive(:available_fonts).with('magick') { @installed }
    allow(described_class).to receive(:font_file) { |path| @fonts[path] }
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
      expect(resolver.resolve(config, italic: false)).to eq(order[index])
      expect(resolver.resolve(config, italic: true)).to eq(order[index])
    end
    @installed = { 'Mine' => nil, 'Mine Italic' => nil }
    expect(resolver.resolve(config, italic: true)).to eq('Mine Italic')
    @installed = { **@installed, 'Mine Slanted' => nil }
    expect(resolver.resolve(config, italic: true)).to eq('Mine Slanted')
    expect(resolver.resolve(config, italic: false)).to eq('Mine')
    @installed = {}
    expect(resolver.resolve(config, italic: false)).to be_nil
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
