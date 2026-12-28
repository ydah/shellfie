# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/animation/frame_builder'

RSpec.describe Shellfie::Animation::FrameBuilder do
  it 'keeps selected lines selected in every frame' do
    config = Shellfie::Config.new(
      lines: [Shellfie::Line.new(prompt: '$ ', command: 'ls', output: "a\nb", selected: true)],
      frames: [Shellfie::Frame.new(prompt: '$ ', type: 'go'), Shellfie::Frame.new(output: 'done')]
    )

    frames = described_class.new(config).build

    expect(frames.map { |frame| frame[:lines].first(3).map(&:selected) }.uniq).to eq([[true, true, true]])
    expect(frames.last[:lines].drop(3).map(&:selected)).to eq([false, false])
  end

  it 'keeps blank lines above the animation' do
    config = Shellfie::Config.new(
      lines: [Shellfie::Line.new(output: 'a'), Shellfie::Line.new(output: '')], frames: [Shellfie::Frame.new(output: 'b')]
    )

    expect(described_class.new(config).build.last[:lines].map(&:output)).to eq(['a', '', 'b'])
  end
end
