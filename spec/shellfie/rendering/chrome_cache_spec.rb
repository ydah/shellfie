# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/rendering/chrome_cache'

RSpec.describe Shellfie::Rendering::ChromeCache do
  it 'draws each window once and removes the files afterwards' do
    cache = described_class.new
    geometry = %i[canvas_width canvas_height scaled_width scaled_height scaled_title_bar margin scaled_radius]
               .to_h { |name| [name, 10] }.merge(shadow: true, lines: ['a'])
    drawn = []
    fetch = ->(changes = {}, transparent: false) { cache.fetch(geometry.merge(changes), transparent: transparent) { |path| drawn << path } }

    first = fetch.call
    expect(File).to exist(first)
    expect(fetch.call({ lines: ['b'] })).to eq(first)
    expect(drawn).to eq([first])

    paths = geometry.except(:lines).keys.map { |name| fetch.call({ name => 11 }) } << fetch.call(transparent: true)
    expect(drawn).to eq([first, *paths])
    expect(drawn.uniq.size).to eq(10)

    cache.cleanup
    expect(drawn.select { |path| File.exist?(path) }).to eq([])
    expect(fetch.call).not_to eq(first)
    cache.cleanup
  end
end
