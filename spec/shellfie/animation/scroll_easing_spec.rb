# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/animation/scroll_easing'

RSpec.describe Shellfie::Animation::ScrollEasing do
  def easing(name, visible_lines: 2)
    described_class.new(Shellfie::Config.new(animation: { scroll_easing: name }, window: { visible_lines: visible_lines }))
  end

  {
    'linear' => { delays: [100, 100, 100], offsets: [0.25, 0.5, 0.75, 1.0] },
    'ease_in' => { delays: [75, 100, 125], offsets: [0.0625, 0.25, 0.5625, 1.0] },
    'ease_out' => { delays: [125, 100, 75], offsets: [0.4375, 0.75, 0.9375, 1.0] },
    'ease_in_out' => { delays: [75, 125, 75], offsets: [0.1464, 0.5, 0.8536, 1.0] }
  }.each do |name, expected|
    it "eases delays and scroll offsets with #{name}" do
      expect(Array.new(3) { |index| easing(name).output_delay(100, index, 3) }).to eq(expected[:delays])
      expect(easing(name).output_delay(100, 0, 1)).to eq(100)

      frames = easing(name).transition_frames(['x'], delay: 163, previous_count: 2)
      expect(frames.map { |frame| frame[:window][:scroll_offset].round(4) }).to eq(expected[:offsets])
      expect(frames.map { |frame| frame[:delay] }).to eq([41, 41, 41, 40])
      expect(frames.map { |frame| frame[:lines] }.uniq).to eq([['x']])
    end
  end

  it 'adds one scroll frame per 40 milliseconds, up to four' do
    counts = [1, 40, 41, 120, 121, 1_000].map { |delay| easing('linear').transition_frames([], delay: delay, previous_count: 2).size }
    expect(counts).to eq([1, 1, 2, 3, 4, 4])
  end

  it 'scrolls only when the window is full' do
    still = [{ lines: [], delay: 100 }]
    expect(easing('linear').transition_frames([], delay: 100, previous_count: 1)).to eq(still)
    expect(easing('linear', visible_lines: nil).transition_frames([], delay: 100, previous_count: 9)).to eq(still)
    expect(easing('linear').transition_frames([], delay: 0, previous_count: 2)).to eq([{ lines: [], delay: 0 }])
  end
end
