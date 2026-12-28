# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'window size' do
  it 'leaves exactly the room that the drawn lines need' do
    [[14, 1.4], [13, 1.33], [17, 1.2]].product([1, 2, 3]).each do |(size, line_height), scale|
      config = Shellfie::Config.new(font: { size: size, line_height: line_height },
                                    lines: Array.new(60) { Shellfie::Line.new(output: 'x') })
      geometry = Shellfie::Renderer.new(config).layout(scale: scale, shadow: false)
      room = geometry[:scaled_height] - geometry[:scaled_title_bar] - (geometry[:scaled_padding] * 2)
      expect(room).to eq(60 * geometry[:scaled_line_height]), "#{size} * #{line_height} at #{scale}: #{room}"
    end
  end
end
