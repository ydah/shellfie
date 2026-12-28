# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/animation/frame_builder'

RSpec.describe Shellfie::Animation::FrameBuilder do
  def build(animation: {}, lines: [], **options)
    frames = (options.delete(:frames) || []).map { |frame| Shellfie::Frame.new(**frame) }
    lines = lines.map { |line| Shellfie::Line.new(**line) }
    animation = { cursor_blink: false, final_delay: 0, typing_speed: 10, command_delay: 0, output_delay: 5 }.merge(animation)
    described_class.new(Shellfie::Config.new(animation: animation, lines: lines, frames: frames, **options)).build
  end

  def screens(frames)
    frames.map { |frame| [frame[:lines].map { |line| line.prompt ? "#{line.prompt}#{line.command}" : line.output }, frame[:delay]] }
  end

  it 'keeps selected lines selected in every frame' do
    frames = build(lines: [{ prompt: '$ ', command: 'ls', output: "a\nb", selected: true }],
                   frames: [{ prompt: '$ ', type: 'go' }, { output: 'done' }])

    expect(frames.map { |frame| frame[:lines].first(3).map(&:selected) }.uniq).to eq([[true, true, true]])
    expect(frames.last[:lines].drop(3).map(&:selected)).to eq([false, false])
  end

  it 'keeps blank lines and commands without a prompt above the animation' do
    frames = build(lines: [{ output: 'a' }, { output: '' }, { command: 'ls' }], frames: [{ output: 'b' }])

    expect(screens(frames)).to eq([[['a', '', 'ls', 'b'], 5]])
  end

  it 'types commands, pauses, and then prints output line by line' do
    frames = build(animation: { command_delay: 7, final_delay: 30 },
                   frames: [{ prompt: '$ ', type: 'ab', output: "1\n2", delay: 20 }, { delay: 3 }])

    expect(screens(frames)).to eq(
      [[['$ a█'], 10], [['$ ab█'], 10], [['$ ab'], 10], [['$ ab'], 7],
       [['$ ab', '1'], 5], [['$ ab', '1', '2'], 5], [['$ ab', '1', '2'], 20],
       [['$ ab', '1', '2'], 3], [['$ ab', '1', '2'], 30]]
    )
  end

  it 'types in chunks and always shows the whole command with the cursor' do
    typed = ->(command) { screens(build(animation: { typing_chunk_size: 2 }, frames: [{ type: command }])).map { |screen, _| screen.last } }

    expect(typed.call('abcd')).to eq(%w[ab█ abcd█ abcd])
    expect(typed.call('abc')).to eq(%w[ab█ abc█ abc])
    expect(typed.call('')).to eq(['█', ''])
  end

  it 'blinks the cursor for half of the pause after a command' do
    frames = build(animation: { cursor_blink: true, command_delay: 25 }, cursor: { style: 'underline' },
                   lines: [{ output: 'top' }], frames: [{ prompt: '$ ', type: 'a', prompt_color: 'green', command_color: 'red' }])

    expect(screens(frames).last(2)).to eq([[['top', '$ a_'], 12], [['top', '$ a'], 13]])
    expect(frames.map { |frame| [frame[:lines].last.prompt_color, frame[:lines].last.command_color] }.uniq).to eq([%w[green red]])
  end

  it 'prints output at once without an output delay' do
    frames = build(animation: { output_delay: 0 }, frames: [{ output: "1\n\n2", output_color: 'red', delay: 9 }, { output: '3' }])

    expect(screens(frames)).to eq([[['1', '', '2'], 9], [['1', '', '2', '3'], 1]])
    expect(frames.last[:lines].map(&:output_color)).to eq(['red', 'red', 'red', nil])
  end

  it 'replaces the whole screen with captured screens' do
    frames = build(lines: [{ output: 'old' }], frames: [{ screen: %w[a b], delay: 4 }, { screen: ['c'], delay: 0 }])

    expect(screens(frames)).to eq([[%w[a b], 4], [['c'], 1]])
  end

  it 'always builds at least one frame' do
    expect(screens(build(lines: [{ output: 'still' }], frames: [{ delay: 0 }]))).to eq([[['still'], 1]])
  end

  it 'varies typing delays within the jitter' do
    delays = build(animation: { typing_speed: 100, typing_jitter: 0.2, seed: 1 }, frames: [{ type: 'a' * 200 }])
             .map { |frame| frame[:delay] }

    expect(delays).to all(be_between(80, 120))
    expect(delays.min).to be < 85
    expect(delays.max).to be > 115
    expect(build(animation: { typing_speed: 1, typing_jitter: 0.9, seed: 1 }, frames: [{ type: 'a' * 50 }])
      .map { |frame| frame[:delay] }.min).to eq(1)
  end

  it 'draws the cursor in its style and color' do
    glyph = ->(cursor) { described_class.new(Shellfie::Config.new(cursor: cursor)).cursor_text }

    expect(%w[block bar underline].map { |style| glyph.call({ style: style }) }).to eq(%w[█ | _])
    expect(glyph.call({ color: '#0a1b2c' })).to eq("\e[38;2;10;27;44m█\e[0m")
  end
end
