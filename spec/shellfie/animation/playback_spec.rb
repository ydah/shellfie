# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'tmpdir'
require 'shellfie/animation/generator'

RSpec.describe Shellfie::Animation::Generator do
  # Each delay becomes one frame that shows its own index.
  def config(delays, animation: {}, **options)
    frames = delays.each_with_index.map { |delay, index| Shellfie::Frame.new(screen: ["frame#{index}"], delay: delay) }
    Shellfie::Config.new(animation: { final_delay: 0 }.merge(animation), frames: frames, window: { width: 120, padding: 5 },
                         headless: true, **options)
  end

  # Records what would be rendered, so that no ImageMagick is needed.
  def fake_rendering
    allow_any_instance_of(Shellfie::Renderer).to receive(:render_layouts) do |_renderer, layouts, paths, **|
      layouts.zip(paths) { |layout, path| File.write(path, layout[:lines].first[:segments].map(&:text).join) }
    end
  end

  def sequence(config, output, **options)
    described_class.new(config).generate(output, format: 'png-sequence', **options)
    timeline = JSON.parse(File.read(File.join(output, 'timeline.json')))
    timeline['frames'].map { |frame| [File.read(File.join(output, frame['file'])), frame['delay_ms']] }
  end

  around { |example| Dir.mktmpdir('shellfie-playback') { |dir| Dir.chdir(dir) { example.run } } }

  describe 'PNG sequences' do
    before { fake_rendering }

    it 'follows the direction, loop offset, and playback speed' do
      {
        {} => [%w[frame0 frame1 frame2], [10, 20, 30]],
        { direction: 'reverse' } => [%w[frame2 frame1 frame0], [30, 20, 10]],
        { direction: 'ping_pong' } => [%w[frame0 frame1 frame2 frame1], [10, 20, 30, 20]],
        { loop_offset: 2 } => [%w[frame2 frame0 frame1], [30, 10, 20]],
        { playback_speed: 2 } => [%w[frame0 frame1 frame2], [5.0, 10.0, 15.0]]
      }.each do |animation, (names, delays)|
        expect(sequence(config([10, 20, 30], animation: animation), 'out')).to eq(names.zip(delays)), animation.inspect
      end
      expect(sequence(config([10, 20], animation: { direction: 'ping_pong' }), 'out')).to eq([['frame0', 10], ['frame1', 20]])
      expect { sequence(config([10, 20], animation: { loop_offset: 2 }), 'out') }
        .to raise_error(Shellfie::ValidationError, /less than the 2 rendered frames/)
    end

    it 'replaces earlier sequences and empty directories but nothing else' do
      Dir.mkdir('empty')
      expect(sequence(config([10]), 'empty').size).to eq(1)
      expect(sequence(config([10, 20]), 'a/b/out').size).to eq(2)
      expect(sequence(config([10]), 'a/b/out').size).to eq(1)
      expect(Dir.children('a/b/out')).to contain_exactly('frame_0000.png', 'timeline.json')
      expect(Dir.children('a/b')).to eq(['out'])

      { 'frame_0000.png' => 'no timeline', 'notes.txt' => 'other file' }.each do |name, reason|
        Dir.mkdir(reason)
        File.write(File.join(reason, name), 'keep')
        File.write(File.join(reason, 'timeline.json'), '{}') if name == 'notes.txt'
        expect { sequence(config([10]), reason) }.to raise_error(Shellfie::FileSystemError, /non-Shellfie/)
        expect(File.read(File.join(reason, name))).to eq('keep')
      end
    end

    it 'keeps the earlier sequence when the new one cannot be put in place' do
      sequence(config([10]), 'out')
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        raise Errno::EACCES if to == 'out' && !from.end_with?('-previous')

        original.call(from, to)
      end

      expect { sequence(config([10, 20]), 'out') }.to raise_error(Errno::EACCES)
      expect(Dir.children('out')).to contain_exactly('frame_0000.png', 'timeline.json')
      expect(Dir.children('.')).to eq(['out'])
    end

    it 'makes the directory readable like any other' do
      skip 'Windows has no POSIX permissions' if Gem.win_platform?

      Dir.mkdir('plain')
      sequence(config([10]), 'out')
      expect(File.stat('out').mode).to eq(File.stat('plain').mode)
    end

    it 'removes its temporary files' do
      directories = []
      allow(Dir).to receive(:mktmpdir).and_wrap_original { |original, *args, &block| original.call(*args, &block).tap { |dir| directories << dir } }

      sequence(config([10]), 'out')
      expect(directories.size).to be >= 2
      expect(directories.select { |dir| Dir.exist?(dir) }).to eq([])
    end
  end

  it 'limits the frames of videos, which repeat what does not change' do
    fake_rendering
    allow(Shellfie::DependencyChecker).to receive(:ensure_ffmpeg)
    allow(Shellfie::Animation::FFmpegEncoder).to receive(:encode) { |_images, path, **| File.write(path, 'video') }
    write = lambda do |format, delay|
      described_class.new(config([delay, 500], animation: { framerate: 10 }, limits: { max_render_frames: 2 })).generate("out.#{format}")
    end

    %w[mp4 webm].each do |format|
      expect { write.call(format, 1_500) }.not_to raise_error
      expect { write.call(format, 1_600) }.to raise_error(Shellfie::ResourceLimitError, /would have 21 frames \(max 20\)/)
    end
    expect { write.call('apng', 1_600) }.not_to raise_error
  end

  it 'limits frames, pixels, and temporary data' do
    fake_rendering
    # Two frames without a shadow.
    geometry = Shellfie::Renderer.new(config([10])).estimate(shadow: false)
    pixels = geometry[:canvas_width] * geometry[:canvas_height] * 2
    render = ->(limits, delays = [500, 500]) { sequence(config(delays, animation: { framerate: 10 }, limits: limits), 'out', shadow: false).size }

    expect(render.call({ max_render_frames: 10, max_total_pixels: pixels, max_temp_bytes: pixels * 4 })).to eq(2)
    expect { render.call({ max_render_frames: 1 }) }.to raise_error(Shellfie::ResourceLimitError, /generate 2 frames \(max 1\)/)
    expect(render.call({ max_render_frames: 2 }, [3_600_000, 500])).to eq(2)
    expect { render.call({ max_total_pixels: pixels - 1 }) }
      .to raise_error(Shellfie::ResourceLimitError, /too large \(#{pixels} pixels, max #{pixels - 1}\)/)
    expect { render.call({ max_temp_bytes: (pixels * 4) - 1 }) }
      .to raise_error(Shellfie::ResourceLimitError, /too large \(#{pixels * 4} bytes/)
  end

  it 'warns when an animation has more frames than expected' do
    fake_rendering
    expect { sequence(config([10, 20], animation: { max_frames: 1 }), 'out') }
      .to output(/generate 2 frames \(max_frames is 1\)/).to_stderr
    expect { sequence(config([10, 20], animation: { max_frames: 2 }), 'out') }.not_to output.to_stderr
  end

  it 'merges only frames that look the same' do
    fake_rendering
    frames = %w[a a b a].map { |text| Shellfie::Frame.new(screen: [text], delay: 10) }
    merged = Shellfie::Config.new(animation: { final_delay: 5 }, frames: frames)
    expect(sequence(merged, 'out')).to eq([['a', 20], ['b', 10], ['a', 15]])
  end

  it 'encodes videos with the configured timing' do
    fake_rendering
    allow(Shellfie::DependencyChecker).to receive_messages(ensure_ffmpeg: nil, ffmpeg_path: 'ffmpeg')
    encoded = nil
    allow(Shellfie::Animation::FFmpegEncoder).to receive(:encode) do |images, path, **options|
      encoded = [images.map { |image| image[:delay] }, options]
      File.write(path, 'video')
    end

    %w[mp4 webm apng].each do |format|
      animation = { framerate: 12, playback_speed: 2, loop_count: 3, apng_prediction: 'mixed' }
      described_class.new(config([10, 20], animation: animation)).generate("out.#{format}")
      expect(encoded).to eq([[10, 20], { format: format, command: 'ffmpeg', framerate: 12, playback_speed: 2.0, loop: false,
                                         loop_count: 3, apng_prediction: 'mixed' }])
      expect(File.read("out.#{format}")).to eq('video')
    end
  end

  it 'writes animations to an IO' do
    fake_rendering
    allow_any_instance_of(described_class).to receive(:combine_to_animation) { |_, _, path, **| File.binwrite(path, 'gif') }
    io = StringIO.new
    described_class.new(config([10])).generate('-', format: 'gif', io: io)
    expect(io.string).to eq('gif')

    described_class.new(config([10, 30], animation: { playback_speed: 2 })).generate('-', format: 'svg', io: io)
    expect(io.string).to include('shellfie-frames 0.02s')
  end

  it 'fits frames into ticks of 10 milliseconds' do
    # Delays in milliseconds and the playback speed => ticks and the index of the frame shown for them.
    {
      [[20, 5], 1] => [[2, 0], [1, 1]],
      [[4, 36], 1] => [[1, 0], [3, 1]],
      [[33, 33, 34], 1] => [[3, 0], [4, 1], [3, 2]],
      [[20, 20], 2] => [[1, 0], [1, 1]],
      [[4, 4, 4, 8], 1] => [[1, 2], [1, 3]],
      [[30, 1, 1, 1, 1], 1] => [[2, 0], [1, 4]],
      [[60, 2, 2, 2, 2], 2] => [[2, 0], [1, 4]],
      [[1, 1], 1] => [[1, 1]]
    }.each do |(delays, speed), expected|
      images = delays.each_with_index.map { |delay, index| { path: index, delay: delay } }
      entries = described_class.new(config([10], animation: { playback_speed: speed })).send(:animation_entries, images)
      expect(entries.map { |ticks, image| [ticks, image[:path]] }).to eq(expected), "#{delays} at #{speed}"
    end
  end

  it 'shows the rendered frames in GIFs whether or not only changes are stored' do
    skip 'ImageMagick is not installed' unless Shellfie::DependencyChecker.imagemagick_available?

    # More frames than the palette samples, with a color that only one of them has.
    screens = Array.new(20) { |index| ["\e[3#{index == 9 ? 1 : 7}mline #{index}", 'fixed', index.even? ? '' : 'MMM'] }
    screens[5] = screens[4]
    frames = screens.map { |screen| Shellfie::Frame.new(screen: screen, delay: 50) }
    { {} => {}, { opacity: 0.2 } => {}, { margin: 8 } => { transparent: true, shadow: true },
      { opacity: 0.2, margin: 8 } => { transparent: true } }.each do |window, options|
      sizes = [true, false].map do |optimize|
        config = Shellfie::Config.new(frames: frames, headless: true, window: { width: 120, padding: 5, **window },
                                      animation: { final_delay: 0, gif_optimize: optimize })
        described_class.new(config).generate('out.gif', shadow: false, **options)
        described_class.new(config).generate('seq', format: 'png-sequence', shadow: false, **options)
        Dir.mkdir('shown') unless Dir.exist?('shown')
        MiniMagick.convert { |convert| convert.merge!(%w[out.gif -coalesce shown/%04d.png]) }
        expected = Dir['seq/*.png'].sort
        expect(Dir['shown/*.png'].size).to eq(expected.size)
        expected.zip(Dir['shown/*.png'].sort) do |source, shown|
          # GIF pixels are either opaque or clear, and ImageMagick 6 rounds plain pixels down, so those in the middle can be both.
          different = [source, shown].map { |path| MiniMagick::Image.open(path).get_pixels('RGBA').flatten(1) }.transpose.count do |left, right|
            next false if left.last.between?(127, 128)

            left.last > 127 ? right.last < 128 || left.zip(right).first(3).any? { |a, b| (a - b).abs > 64 } : right.last > 127
          end
          expect(different).to eq(0), "#{shown} #{window} optimize: #{optimize}: #{different} pixels"
        end
        FileUtils.rm_rf(%w[seq shown])
        File.size('out.gif')
      end
      expect(sizes.first).to be < sizes.last
    end
  end

  it 'stays interrupted when the threads that it stops fail' do
    main = Thread.current
    expect do
      described_class.new(config([50])).send(:map_in_threads, [[1]]) do
        main.raise(Interrupt)
        sleep
      ensure
        raise Shellfie::RenderError, 'ImageMagick stopped'
      end
    end.to raise_error(Interrupt)
  end

  it 'draws the same frames as PNG when plain pixels would fill the disk' do
    skip 'ImageMagick is not installed' unless Shellfie::DependencyChecker.imagemagick_available?

    frames = Hash.new { |hash, extension| hash[extension] = {} }
    allow_any_instance_of(Shellfie::Renderer).to receive(:render_layouts).and_wrap_original do |original, layouts, paths, **options|
      original.call(layouts, paths, **options)
      paths.each { |path| frames[File.extname(path)][File.basename(path, '.*')] = MiniMagick::Image.new(path).get_pixels('RGB').flatten }
    end
    [512 * 1024 * 1024, 0].each do |limit|
      stub_const('Shellfie::Animation::Generator::MAX_RAW_BYTES', limit)
      described_class.new(config([50, 50, 50])).generate('out.gif', shadow: false)
      expect(MiniMagick::Image.new('out.gif').layers.size).to eq(3)
    end

    pam, png = frames.values_at('.pam', '.png')
    expect(pam.keys).to match_array(png.keys)
    # ImageMagick 6 rounds plain pixels down.
    png.each { |name, pixels| expect(pixels.zip(pam[name]).map { |left, right| (left - right).abs }.max).to be <= 1 }
  end

  it 'encodes GIF timing and loops and keeps every frame of slow animations' do
    skip 'ImageMagick is not installed' unless Shellfie::DependencyChecker.imagemagick_available?

    identify = lambda do |config|
      described_class.new(config).generate('out.gif', shadow: false)
      delays = MiniMagick::Image.new('out.gif').layers.map { |layer| Integer(layer['%T']) }
      [delays, File.binread('out.gif')[/NETSCAPE2\.0\x03\x01(..)/mn, 1]&.unpack1('v')]
    end

    expect(identify.call(config([100, 250], animation: { loop: true }))).to eq([[10, 25], 0])
    expect(identify.call(config([100, 250], animation: { playback_speed: 0.5, loop_count: 4 })))
      .to match([[20, 50], be_between(3, 4)])
    # 1 ms frames cannot be shown in 10 ms ticks: the last frame of each tick wins.
    expect(identify.call(config([1] * 24)).first.sum).to eq(2)
  end
end
