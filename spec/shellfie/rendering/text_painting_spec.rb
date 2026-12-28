# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/renderer'

RSpec.describe Shellfie::Rendering::TextPainting do
  def signature(output)
    config = Shellfie::Config.new(lines: [Shellfie::Line.new(output: output)], window: { width: 200 })
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.png')
      Shellfie::Renderer.new(config).render(path, shadow: false)
      MiniMagick::Image.open(path).signature
    end
  end

  it 'keeps leading spaces' do
    expect(signature('  x')).not_to eq(signature('x'))
  end

  it 'never replaces text that starts with @ by the contents of a file' do
    Tempfile.create('secret') do |file|
      before = signature("@#{file.path}")
      file.write('LEAKED')
      file.flush

      expect(signature("@#{file.path}")).to eq(before)
    end
  end

  it 'draws percent escapes and backslashes literally' do
    expect(signature('%w')).not_to eq(signature('220'))
    expect(signature('%w')).not_to eq(signature('%h'))
    expect(signature('a\\nb')).not_to eq(signature('a'))
  end

  it 'draws bold and italic text differently from regular text' do
    signatures = ['x', "\e[1mx\e[0m", "\e[3mx\e[0m"].map { |text| signature(text) }

    expect(signatures.uniq.size).to eq(3)
  end
end
