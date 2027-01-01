# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/cli'
require 'shellfie/animation/generator'

RSpec.describe 'animation output support' do
  it 'accepts event-duration PNG sequences as an animated CLI format' do
    expect(Shellfie::CLI::Generate::ANIMATED_FORMATS).to include('png-sequence')
  end

  it 'plays every frame of an animated SVG with one stepped animation and no ImageMagick' do
    config = Shellfie::Config.new(
      animation: { typing_speed: 100, command_delay: 0, final_delay: 1_000, loop: true, cursor_blink: false },
      frames: [Shellfie::Frame.new(prompt: '$ ', type: 'hi'), Shellfie::Frame.new(output: '日本 <ok>', delay: 500)]
    )
    expect(Shellfie::DependencyChecker).not_to receive(:ensure_imagemagick)

    Dir.mktmpdir do |dir|
      svg_path = File.join(dir, 'demo.svg')
      html_path = File.join(dir, 'demo.html')
      Shellfie.render(config, output: svg_path)
      Shellfie.render(config, output: html_path)

      svg = File.read(svg_path)
      expect(svg).to include('shellfie-frames 1.8s step-end infinite', 'prefers-reduced-motion', '&lt;ok&gt;')
      expect(svg.scan(/[\d.]+% \{ transform/).size).to eq(5)
      ids = svg.scan(/<g id="(l\d+)">/).flatten
      expect(svg.scan(/href="#(l\d+)"/).flatten.uniq).to match_array(ids)
      expect(File.read(html_path)).to include('<!doctype html>', 'shellfie-frames', "$ hi\n日本 &lt;ok&gt;</pre>")
    end
  end

  it 'stops an animated SVG after the configured number of loops' do
    config = Shellfie::Config.new(animation: { loop_count: 2 }, frames: [Shellfie::Frame.new(output: 'ok', delay: 10)])

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'demo.svg')
      Shellfie.render(config, output: path)
      expect(File.read(path)).to match(/step-end 2 both/)
    end
  end

  it 'accepts APNG as an animated CLI format' do
    config = Shellfie::Config.new(frames: [Shellfie::Frame.new(output: 'ok')])
    generator = instance_double(Shellfie::Animation::Generator, generate: 'out.apng')

    allow(Shellfie::Parser).to receive(:parse).with('config.yml').and_return(config)
    allow(Shellfie::DependencyChecker).to receive(:ensure_imagemagick)
    allow(Shellfie::DependencyChecker).to receive(:ensure_ffmpeg)
    expect(Shellfie::Animation::Generator).to receive(:new).and_return(generator)

    Dir.mktmpdir do |dir|
      output = File.join(dir, 'out.apng')
      Shellfie::CLI.new(['generate', 'config.yml', '-o', output, '--format', 'apng', '--quiet']).run
    end
  end

  it 'applies theme GIF palettes through a remap image' do
    config = Shellfie::Config.new(animation: { palette: 'theme', dither: false })
    theme = Shellfie::Themes::Registry.resolve(config)
    palette = Shellfie::Animation::GIFPalette.new(config: config, theme: theme)
    convert = double('MiniMagick::Tool::Convert')

    allow(palette).to receive(:write_theme_palette).and_return('theme-palette.png')
    expect(convert).to receive(:dither).with('None')
    expect(convert).to receive(:remap).with('theme-palette.png')
    expect(convert).to receive(:colors).with(a_value_between(16, 256))

    palette.apply(convert)
  ensure
    palette&.cleanup
  end

  { 'changed regions' => true, 'whole frames' => false }.each do |name, optimize|
    it "makes the same GIF of #{name} in parts as at once" do
      Dir.mktmpdir do |dir|
        screens = ["\e[31mred", "\e[32mgreen", "\e[34mblue", 'plain', "\e[31mred", "\e[35mpink"]
        frames = screens.each_with_index.map { |text, index| Shellfie::Frame.new(screen: [text] * (index + 1), delay: 100 * (index + 1)) }
        config = Shellfie::Config.new(animation: { gif_optimize: optimize, loop_count: 3 }, frames: frames, window: { width: 160, padding: 5 })
        read = lambda do |path|
          Shellfie::Animation::Generator.new(config).generate(path, shadow: false)
          [MiniMagick.convert { |convert| convert << path << '-coalesce' << '-depth' << '8' << 'rgba:-' },
           MiniMagick.identify { |identify| identify.format('%T %D %W %H\n') << path }]
        end
        whole = read.call(File.join(dir, 'whole.gif'))
        stub_const('Shellfie::Animation::Generator::MAX_GIF_BATCH_PIXELS', 2_000)
        expect(Shellfie::Animation::GIFFile).to receive(:join).and_call_original

        expect(read.call(File.join(dir, 'parts.gif')) == whole).to be(true)
        expect(File.binread(File.join(dir, 'parts.gif')).scan('NETSCAPE2.0').size).to eq(1)
      end
    end
  end

  it 'keeps pauses in GIFs that are longer than one frame can be' do
    config = Shellfie::Config.new(frames: [Shellfie::Frame.new(output: 'one', delay: 655_350), Shellfie::Frame.new(output: 'two', delay: 1_500_000)],
                                  animation: { final_delay: 100 })
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'long.gif')
      Shellfie::Animation::Generator.new(config).generate(path)
      delays = MiniMagick.identify { |identify| identify.format('%T ') << path }.split.map(&:to_i)
      expect(delays.sum).to be_within(50).of(65_535 + 150_000)
      expect(delays.max).to eq(65_535)
    end
  end

  [false, true].each do |transparent|
    it "makes the same #{transparent ? 'transparent' : 'opaque'} WebP in parts as at once" do
      Dir.mktmpdir do |dir|
        # The first two parts meet between screens that look the same, and the next ones where text disappears.
        screens = ['one', "\e[31mtwo", "one\nlong line", 'same', "\e[0msame", "a\nb\nc", "\e[32mgreen", "much\nmore\ntext here", '', 'end']
        frames = screens.each_with_index.map { |text, index| Shellfie::Frame.new(screen: text.split("\n"), delay: 100 * (index + 1)) }
        config = Shellfie::Config.new(frames: frames, animation: { loop_count: 3 }, window: { width: 160, padding: 5, visible_lines: 3 })
        read = lambda do |path|
          Shellfie::Animation::Generator.new(config).generate(path, transparent: transparent)
          [MiniMagick.convert { |convert| convert << path << '-depth' << '8' << 'rgba:-' },
           MiniMagick.identify { |identify| identify.format('%T %W %H\n') << path }, File.binread(path)[/ANIM.{8}(..)/mn, 1]]
        end
        whole = read.call(File.join(dir, 'whole.webp'))
        stub_const('Shellfie::Animation::Generator::MAX_WEBP_BATCH_PIXELS', 1)
        joined = nil
        allow(Shellfie::Animation::WebPFile).to receive(:join).and_wrap_original { |join, *args| joined = join.call(*args) }

        expect(read.call(File.join(dir, 'parts.webp')) == whole).to be(true)
        expect(joined).to be(true)
      end
    end
  end

  it 'does not join WebP files whose repeated image is cleared, or that are not animated' do
    Dir.mktmpdir do |dir|
      file = lambda do |name, *flags|
        chunks = flags.map { |flag| ['ANMF', "#{"\0" * 12}\x0A\0\0#{flag.chr}".b] }
        File.join(dir, name).tap { |path| Shellfie::Animation::WebPFile.send(:write, path, chunks) }
      end
      output = File.join(dir, 'out.webp')
      join = ->(*paths) { Shellfie::Animation::WebPFile.join(paths.map { |path| [path, 10] }, output) }

      expect(join.call(file.call('a', 0, 0), file.call('b', 1, 0))).to be(false)
      expect(join.call(file.call('c'), file.call('b', 0, 0))).to be(false)
      expect(File.exist?(output)).to be(false)
      expect(join.call(file.call('a', 0, 1), file.call('b', 0, 0), file.call('c'))).to be(true)
      # The image of the last file looks like the one before it, which takes its time.
      expect(File.binread(output).scan(/ANMF.{16}(...)/mn).flatten).to eq(["\x0A\0\0", "\x0A\0\0", "\x14\0\0"].map(&:b))
    end
  end

  it 'finds the colors of thin lines in large regions that are sampled' do
    Dir.mktmpdir do |dir|
      black, red, green = ["\0\0\0\xFF", "\xFF\0\0\xFF", "\0\xFF\0\xFF"].map(&:b)
      pixels = Array.new(20) { |row| Array.new(40) { |column| if row == 7 then red else column == 9 ? green : black end } }.join
      regions = Array.new(6) do |index|
        path = File.join(dir, "#{index}.pam")
        File.binwrite(path, Shellfie::Animation::FrameFile.rgba_header(40, 20) + (index.zero? || index == 5 ? black * 800 : pixels))
        [40, 20, 0, 0, path]
      end
      stub_const('Shellfie::Animation::GIFPalette::MAX_SAMPLED_PIXELS', 1_200)
      palette = Shellfie::Animation::GIFPalette.new(config: Shellfie::Config.new, theme: Shellfie::Themes::Registry.resolve(Shellfie::Config.new))
      # The lines are only in the changed regions, not in the first and last frames.
      images = [regions.first, regions.last].map { |region| { path: region.last } }

      path = palette.send(:write_global_palette, images, regions)
      colors = MiniMagick.convert { |convert| convert << path << '-depth' << '8' << 'rgba:-' }.b.scan(/..../mn)
      expect(colors).to match_array([black, red, green])
    ensure
      palette&.cleanup
    end
  end

  it 'builds a global GIF palette from all frames' do
    config = Shellfie::Config.new(animation: { palette: 'global', dither: true })
    theme = Shellfie::Themes::Registry.resolve(config)
    palette = Shellfie::Animation::GIFPalette.new(config: config, theme: theme)
    convert = double('MiniMagick::Tool::Convert')
    images = [{ path: 'frame-1.png' }, { path: 'frame-2.png' }]

    allow(palette).to receive(:write_global_palette).with(images, nil).and_return('global-palette.png')
    expect(convert).to receive(:dither).with('FloydSteinberg')
    expect(convert).to receive(:remap).with('global-palette.png')

    palette.apply(convert, images: images)
  ensure
    palette&.cleanup
  end

  it 'passes GIF color and WebP quality settings to ImageMagick' do
    config = Shellfie::Config.new(
      animation: {
        gif_colors: 32, webp_lossless: false, webp_quality: 72, webp_method: 5, webp_near_lossless: 80
      }
    )
    theme = Shellfie::Themes::Registry.resolve(config)
    palette = Shellfie::Animation::GIFPalette.new(config: config, theme: theme)
    gif = double('gif')
    allow(palette).to receive(:write_global_palette).and_return(nil)
    expect(gif).to receive(:dither).with('FloydSteinberg')
    expect(gif).to receive(:colors).with(32)
    palette.apply(gif, images: [{ path: 'frame.png' }])

    webp = double('webp')
    expect(webp).to receive(:define).with('webp:lossless=false')
    expect(webp).to receive(:define).with('webp:method=5')
    expect(webp).to receive(:define).with('webp:near-lossless=80')
    expect(webp).to receive(:quality).with(72)
    Shellfie::Animation::Generator.new(config).send(:configure_animation_format, webp, 'webp', images: [], palette: nil)
  ensure
    palette&.cleanup
  end

  it 'spends more effort on lossy WebP than on lossless WebP' do
    { true => 1, false => 4 }.each do |lossless, method|
      webp = double('webp', quality: nil)
      allow(webp).to receive(:define)
      config = Shellfie::Config.new(animation: { webp_lossless: lossless })
      Shellfie::Animation::Generator.new(config).send(:configure_animation_format, webp, 'webp', images: [], palette: nil)
      expect(webp).to have_received(:define).with("webp:method=#{method}")
    end
  end

  it 'prefixes APNG outputs for ImageMagick' do
    expect(Shellfie::Rendering::ImageMagickCommandBuilder.output_path('out.apng', format: 'apng')).to eq('apng:out.apng')
  end

  it 'reuses chrome cache entries for matching geometry' do
    cache = Shellfie::Rendering::ChromeCache.new
    geometry = { canvas_width: 100, canvas_height: 50, scaled_width: 100, scaled_height: 50,
                 scaled_title_bar: 20, margin: 0, shadow: false, scaled_radius: 0 }

    Dir.mktmpdir do
      first = cache.fetch(geometry, transparent: false) { |path| File.write(path, 'base') }
      second = cache.fetch(geometry, transparent: false) { |path| File.write(path, 'other') }

      expect(second).to eq(first)
      expect(File.read(first)).to eq('base')
      cache.cleanup
      expect(File.exist?(first)).to be false
    end
  end
end
