# frozen_string_literal: true

require 'spec_helper'
require 'mini_magick'
require 'tmpdir'
require 'shellfie/animation/ffmpeg_encoder'
require 'shellfie/dependency_checker'

RSpec.describe Shellfie::Animation::FFmpegEncoder do
  around { |example| Dir.mktmpdir('shellfie-ffmpeg') { |dir| Dir.chdir(dir) { example.run } } }

  # Only the size of a PNG is read before ffmpeg runs.
  def png_header(width, height)
    File.binwrite('frame.png', "\x89PNG\r\n\x1A\n\0\0\0\rIHDR".b + [width, height].pack('N2'))
    'frame.png'
  end

  it 'repeats the last pixels when a video needs an even size' do
    begin
      Shellfie::DependencyChecker.ensure_ffmpeg
      Shellfie::DependencyChecker.ensure_imagemagick
    rescue Shellfie::DependencyError => e
      skip e.message
    end

    { '61x41' => '62x42', '60x41' => '60x42', '60x40' => '60x40' }.each do |size, even|
      MiniMagick.convert { |convert| convert.merge!(['-size', size, 'xc:#5599dd', 'png32:frame.png']) }
      %w[mp4 webm].each do |format|
        described_class.encode([{ path: File.expand_path('frame.png'), delay: 100 }], "out.#{format}", format: format,
                               command: Shellfie::DependencyChecker.ffmpeg_path, framerate: 10, playback_speed: 1.0, loop: false)
        expect(system(Shellfie::DependencyChecker.ffmpeg_path, '-v', 'error', '-y', '-i', "out.#{format}", '-frames:v', '1', 'out.png')).to be(true)
        image = MiniMagick::Image.open('out.png')
        expect(image.dimensions.join('x')).to eq(even)
        expect(image.get_pixels.flatten(1).uniq).to all(match([be_within(6).of(0x55), be_within(6).of(0x99), be_within(6).of(0xdd)]))
      end
    end
  end

  it 'encodes video at the requested rate and playback speed' do
    status = instance_double(Process::Status, success?: true)
    captured = nil
    allow(Open3).to receive(:capture3) do |*args|
      captured = [args, File.read(args[args.index('-i') + 1])]
      ['', '', status]
    end

    described_class.encode(
      [{ path: png_header(61, 40), delay: 1_000 }],
      '/tmp/out.mp4',
      format: 'mp4',
      command: 'ffmpeg',
      framerate: 24,
      playback_speed: 2.0,
      loop: false
    )

    args, concat = captured
    expect(args).to include('-vf', a_string_starting_with('fps=24,').and(including('right=1:bottom=0')), '-fps_mode', 'cfr', '-t', '0.5')
    expect(concat).to include('duration 0.5')
  end

  it 'encodes APNG as decodable 8-bit frames at the requested rate' do
    status = instance_double(Process::Status, success?: true)
    allow(Open3).to receive(:capture3).and_return(['', '', status])

    described_class.encode(
      [{ path: '/tmp/frame.png', delay: 750 }],
      '/tmp/out.apng',
      format: 'apng',
      command: 'ffmpeg',
      framerate: 30,
      playback_speed: 1.5,
      loop: true
    )

    expect(Open3).to have_received(:capture3).with(
      'ffmpeg', '-y', '-f', 'concat', '-safe', '0', '-i', anything,
      '-vf', 'fps=30,format=rgba', '-fps_mode', 'cfr', '-t', '0.5',
      '-plays', '0', '-f', 'apng', '/tmp/out.apng'
    )
  end

  it 'duplicates the APNG tail so concat honors its duration' do
    status = instance_double(Process::Status, success?: true)
    concat = nil
    allow(Open3).to receive(:capture3) do |*args|
      concat = File.read(args[args.index('-i') + 1])
      ['', '', status]
    end

    described_class.encode(
      [{ path: '/tmp/frame.png', delay: 750 }],
      '/tmp/out.apng',
      format: 'apng',
      command: 'ffmpeg',
      framerate: 30,
      playback_speed: 1.0,
      loop: true
    )

    expect(concat.scan(/^file /).size).to eq(2)
  end

  it 'passes APNG loop count and prediction settings as argv' do
    status = instance_double(Process::Status, success?: true)
    allow(Open3).to receive(:capture3).and_return(['', '', status])

    described_class.encode(
      [{ path: '/tmp/frame.png', delay: 100 }], '/tmp/out.apng',
      format: 'apng', command: 'ffmpeg', framerate: 30, playback_speed: 1.0, loop: false,
      loop_count: 3, apng_prediction: 'mixed'
    )

    expect(Open3).to have_received(:capture3).with(
      'ffmpeg', '-y', '-f', 'concat', '-safe', '0', '-i', anything,
      '-vf', 'fps=30,format=rgba', '-fps_mode', 'cfr', '-t', '0.1',
      '-plays', '3', '-pred', 'mixed', '-f', 'apng', '/tmp/out.apng'
    )
  end

  it 'gives a zero-delay still frame a decodable video duration' do
    status = instance_double(Process::Status, success?: true)
    args = nil
    allow(Open3).to receive(:capture3) { |*value|
      args = value
      ['', '', status]
    }

    described_class.encode(
      [{ path: png_header(60, 40), delay: 0 }], '/tmp/out.mp4',
      format: 'mp4', command: 'ffmpeg', framerate: 25, playback_speed: 1.0, loop: false
    )

    expect(args[args.index('-t') + 1].to_f).to be >= 0.04
  end
end
