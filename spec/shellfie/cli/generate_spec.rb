# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'stringio'
require 'tmpdir'

RSpec.describe Shellfie::CLI do
  # Returns the exit status, standard output, and standard error.
  def shellfie(*args)
    original = [$stdout, $stderr]
    $stdout = StringIO.new
    $stderr = StringIO.new
    status = 0
    begin
      described_class.new(args).run
    rescue SystemExit => e
      status = e.status
    end
    [status, $stdout.string, $stderr.string]
  ensure
    $stdout, $stderr = original
  end

  around do |example|
    Dir.mktmpdir('shellfie-generate') do |dir|
      Dir.chdir(dir) do
        File.write('ok.yml', "lines:\n  - output: still\n")
        File.write('anim.yml', "frames:\n  - output: moving\n")
        example.run
      end
    end
  end

  describe 'generate' do
    before { allow(Shellfie::DependencyChecker).to receive(:ensure_imagemagick) }

    {
      [] => [1, 'Input file is required'],
      %w[none*.yml] => [1, 'Input file is required'],
      %w[missing.yml] => [2, 'not found: missing.yml'],
      %w[- --format svg] => [1, 'Output is required when reading stdin'],
      %w[ok.yml anim.yml -o - --format svg] => [1, 'stdout output supports only one input file'],
      %w[ok.yml -o -] => [1, '--format is required when writing to stdout'],
      %w[ok.yml -o - --format svg --check] => [1, '--check cannot write to stdout'],
      %w[ok.yml -o old.svg --check --force] => [1, '--check cannot be combined'],
      %w[ok.yml -o old.svg --check --manifest m.json] => [1, '--check cannot be combined'],
      %w[ok.yml -o - --format svg --manifest m.json] => [1, '--manifest cannot be used'],
      %w[ok.yml -o new.svg --manifest -] => [1, 'Manifest output cannot be stdout'],
      %w[ok.yml -o new.svg --manifest ok.yml --force] => [1, 'Manifest path conflicts with an input file'],
      %w[ok.yml -o new.svg --manifest old.svg] => [5, 'already exists: old.svg'],
      %w[anim.yml -o - --format png-sequence] => [1, 'PNG sequence output cannot be written to stdout'],
      %w[anim.yml -o . --format png-sequence] => [1, 'PNG sequence output contains an input file'],
      %w[anim.yml -o seq --format png-sequence --manifest seq/m.json] => [1, 'conflicts with a PNG sequence directory'],
      %w[anim.yml -o seq/a --format png-sequence --manifest seq] => [1, 'conflicts with a PNG sequence directory'],
      %w[anim.yml -o full --format png-sequence --force] => [5, 'Refusing to replace a non-Shellfie directory: full'],
      %w[ok.yml -o new.mp4] => [1, 'static output does not support .mp4; add --animate'],
      %w[ok.yml -o new.jpg] => [1, 'static output does not support .jpg; use png, '],
      %w[anim.yml -o new.png] => [1, 'animated output does not support .png; use gif, '],
      %w[ok.yml anim.yml -o new.svg] => [1, 'new.svg is one file for several inputs; use a directory or a name such as {name}.svg'],
      %w[anim.yml -o new.mp4 --transparent] => [1, 'MP4 output does not support transparency'],
      %w[ok.yml -o {name}-{nope}.svg] => [2, 'Unknown output template placeholder: {nope}'],
      %w[ok.yml -o old.svg] => [5, 'already exists: old.svg (use --force to overwrite)'],
      %w[ok.yml -o missing.svg --check] => [5, 'Output is missing: missing.svg'],
      %w[ok.yml -o old.svg/new.svg] => [5, 'Output directory is not writable'],
      %w[ok.yml -o new.svg --command ls] => [1, '--command requires --text'],
      %w[ok.yml -o new.svg --text --prompt >] => [1, '--prompt requires --command'],
      ['ok.yml', '-o', 'new.svg', '--text', '--command', 'x', '--prompt', "a\nb"] => [2, 'prompt must be a single line'],
      %w[ok.yml -o new.svg --tail 2] => [1, '--head and --tail require --text'],
      %w[ok.yml -o new.svg --highlight 2] => [1, '--highlight requires --text'],
      %w[ok.yml -o new.svg --line-numbers] => [1, '--line-numbers requires --text'],
      %w[ok.yml -o new.svg --redact x] => [1, '--redact requires --text'],
      %w[ok.yml -o new.gif --text --animate --line-numbers] => [1, '--line-numbers requires a still image'],
      %w[ok.yml -o new.svg --transparent --background fff] => [1, '--transparent cannot be combined with --background'],
      %w[ok.yml -o new.svg --text --highlight 3-2] => [2, 'highlight must be line numbers, such as 3,5-7'],
      %w[ok.yml -o new.svg --text --highlight 1,] => [2, 'highlight must be line numbers, such as 3,5-7'],
      %w[ok.yml -o new.svg --text --highlight 0] => [2, 'highlight must be line numbers, such as 3,5-7'],
      %w[ok.yml -o new.svg --text --highlight /a] => [2, 'highlight pattern must look like /error/'],
      %w[ok.yml -o new.svg --text --highlight /(/] => [2, 'highlight pattern is invalid: '],
      %w[ok.yml -o new.svg --text --highlight /nope/] => [1, 'No line matches /nope/'],
      %w[ok.yml -o new.svg --text --tail 1 --highlight /lines/] => [1, '--head and --tail omit every line to highlight'],
      %w[ok.yml -o new.svg --text --highlight 1-999999] => [1, 'Line 999999 cannot be highlighted'],
      %w[ok.yml -o new.gif --text --animate --highlight 1] => [1, '--highlight requires a still image'],
      %w[ok.yml -o new.svg --font-size 0] => [2, 'font size must be between 1 and 200'],
      %w[ok.yml -o new.svg --text --head 0] => [2, 'the number of lines must be positive'],
      %w[missing.log -o new.svg --text] => [1, 'Text file not found: missing.log'],
      %w[out.log -o new.svg] => [2, 'must be a YAML mapping; add --text to render terminal output'],
      %w[demo.cast -o new.svg] => [2, '; use shellfie replay for recordings'],
      %w[missing.log -o new.svg] => [2, "Configuration file not found: missing.log\n"],
      %w[ok.yml --bogus] => [1, 'invalid option: --bogus'],
      %w[ok.yml --preset nope] => [2, 'preset must be one of: readme'],
      %w[ok.yml -o new.svg --theme nope] => [2, "Invalid theme 'nope'"],
      %w[ok.yml -o new.svg --margin -1] => [2, 'window.margin must be a non-negative integer'],
      %w[ok.yml -o new.svg --background red] => [2, 'background must be one or two colors'],
      %w[ok.yml -o new.svg --background fff,] => [2, 'background must be one or two colors'],
      %w[ok.yml -o new.svg --background fff,000,fff] => [2, 'background must be one or two colors'],
      %w[ok.yml -o new.svg --background ffff] => [2, 'background must be one or two colors']
    }.each do |args, (status, message)|
      it "rejects #{args.join(' ')} without writing anything" do
        Dir.mkdir('full')
        File.write('full/notes.txt', 'keep')
        File.write('out.log', "done\n")
        File.write('demo.cast', %({"version":2,"width":80,"height":24}\n[0.1,"o","a"]\n))
        File.write('old.svg', 'keep')
        contents = -> { Dir.glob('**/*').to_h { |path| [path, File.file?(path) && File.read(path)] } }
        before = contents.call

        expect(shellfie('generate', *args)).to match([status, '', include(message)])
        expect(contents.call).to eq(before)
      end
    end

    it 'reports NUL characters in settings without a backtrace' do
      expect(shellfie('generate', 'ok.yml', '-o', 'new.png', '--font', "a\0b"))
        .to match([2, '', /\AError: .* must not contain NUL characters\n\z/])
    end

    it 'names outputs after their inputs and reports them' do
      expect(shellfie('generate', 'ok.yml', '--format', 'svg')).to eq([0, '', "Generated: ./ok.svg\n"])
      expect(shellfie('g', 'ok.yml', '-o', 'a/b/new.svg', '--quiet', '--verbose')).to eq([0, '', ''])
      expect(shellfie('generate', '*.yml', '-o', 'out/', '--format', 'svg'))
        .to eq([0, '', "Generated: out/anim.svg\nGenerated: out/ok.svg\n"])
      expect(shellfie('generate', 'ok.yml', 'anim.yml', '-o', 'out', '--format', 'html', '--quiet').first).to eq(0)
      expect(shellfie('generate', 'ok.yml', '-o', '{name}/{theme}-{scale}.{format}', '--format', 'txt', '--quiet').first).to eq(0)
      expect(Dir.glob('**/*.{svg,html,txt}'))
        .to match_array(%w[a/b/new.svg ok.svg ok/macos-1.txt out/anim.html out/anim.svg out/ok.html out/ok.svg])
      expect(File.read('out/anim.svg')).to include('shellfie-frames')
      expect(File.read('out/ok.svg')).not_to include('shellfie-frames')
      expect(shellfie('generate', 'ok.yml', '-o', 'v.svg', '--verbose').last)
        .to eq("Rendering image to v.svg\nGenerated: v.svg\n")
      expect(shellfie('generate', 'anim.yml', '-o', 'v2.svg', '--verbose').last)
        .to eq("Rendering animation to v2.svg\nGenerated: v2.svg\n")
    end

    it 'writes one output to standard output without announcing it' do
      %w[svg html].product(%w[ok anim]).each do |format, name|
        shellfie('generate', "#{name}.yml", '-o', "file.#{format}", '--force')
        status, output, messages = shellfie('generate', "#{name}.yml", '-o', '-', '--format', format, '--verbose')
        expect([status, output.b]).to eq([0, File.binread("file.#{format}")])
        expect(messages).to match(/\ARendering \w+ to -\n\z/)
      end
      expect(shellfie('generate', 'ok.yml', '-o', '-', '--format', 'txt')).to eq([0, "still\n", ''])
    end

    describe '--text' do
      def svg(text, *options)
        File.binwrite('out.log', text)
        expect(shellfie('generate', 'out.log', '--text', '--format', 'svg', '--no-shadow', '--force', '--quiet', *options)).to eq([0, '', ''])
        File.read('out.svg')
      end

      def columns(svg)
        svg[/<clipPath id="content-clip"><rect x="\d+" y="\d+" width="(\d+)"/, 1].to_i / 8.4
      end

      it 'renders terminal output in a window that fits it' do
        text = "\e[32mgreen\e[0m <a>\r\n10%\r100%\n#{'x' * 100}\n\n"
        expect(columns(svg(text))).to be_between(100, 100.5)
        expect(columns(svg('日本' * 20))).to be_between(80, 80.5)
        expect(columns(svg('hi'))).to be_between(30, 32)
        expect(columns(svg('x' * 500))).to be_between(160, 160.5)
        expect(columns(svg(text, '--width', '460'))).to be_between(50, 50.5)

        File.binwrite('out.log', "#{text}bad \xff byte\n")
        expect(shellfie('generate', 'out.log', '--text', '-o', 'out.txt').first).to eq(0)
        expect(File.read('out.txt', encoding: 'UTF-8'))
          .to eq("green <a>\n100%\n#{'x' * 100}\n\nbad \uFFFD byte\n")
      end

      def text(content, *options, format: 'txt')
        File.binwrite('out.log', content)
        expect(shellfie('generate', 'out.log', '--text', '-o', "out.#{format}", '--force', '--quiet', *options)).to eq([0, '', ''])
        File.read("out.#{format}")
      end

      it 'keeps only what programs that redraw their lines leave on the screen' do
        expect(text("a: 10%\nb: 10%\n\e[2Aa: \e[32mdone\e[0m\e[K\n\e[Kb: done\nend\n\n")).to eq("a: done\nb: done\nend\n")
        expect(text("old\nold\n\e[H\e[2Jnew\n")).to eq("new\n")
        expect(text("#{"line\n" * 300}\e[Alast\n")).to eq("#{"line\n" * 299}last\n")
        expect(text("\e(0lqk\nx\e(B \e(0x\nmqj\e(B q\n")).to eq("┌─┐\n│ │\n└─┘ q\n")
        expect(text("\uFEFFabc\e[2D\e[@X\n")).to eq("aXbc\n")
        expect(text("abcd\e[4D\e[2X\n")).to eq("  cd\n")
        expect(text("-\e[5b\n")).to eq("------\n")
        expect(text("1\n\e[A#{'x' * 200}\n2\n")).to eq("#{'x' * 160}\n#{'x' * 40}\n2\n")
        expect(text("\e[1A\e[31mred\e[0m\n", format: 'svg')).to match(/fill="#[0-9a-f]{6}"[^>]*>red</)

        File.write('out.log', "\e[A#{"\n" * 50_000}")
        expect(shellfie('generate', 'out.log', '--text', '-o', 'x.svg'))
          .to eq([1, '', "Error: Text that controls the screen is too long (max 50000 lines)\n"])
      end

      it 'changes the font size, keeps the font of the theme, and fits the window' do
        shape = lambda do |svg|
          [svg[/<text [^>]*xml:space[^>]*font-family="([^"]*)"/, 1], svg[/<text [^>]*xml:space[^>]*font-size="(\d+)"/, 1].to_i, svg[/<svg [^>]*width="(\d+)"/, 1].to_i]
        end
        line = 'x' * 60
        %w[macos ubuntu windows].each do |theme|
          family, size, width = shape.call(text(line, '--theme', theme, format: 'svg'))
          expect(size).to eq(14)
          expect(shape.call(text(line, '--theme', theme, '--font-size', '24', format: 'svg')))
            .to match([family, 24, be_within(2).of(width + (60 * 10 * 0.6))])
        end

        cast = [{ version: 2, width: 60, height: 4 }, [0.1, 'o', line]].map { |entry| JSON.generate(entry) }.join("\n")
        File.write('demo.cast', cast)
        small, large = [[], %w[--font-size 24]].map do |options|
          expect(shellfie('replay', 'demo.cast', '-o', 'demo.svg', '--force', '--quiet', *options).first).to eq(0)
          shape.call(File.read('demo.svg'))
        end
        expect(large).to match([small[0], 24, be_within(2).of((60 * 24 * 0.6) + 160)])

        expect(text(line, '--theme', 'windows', '--font', 'My Mono', format: 'svg')).to include('font-family="My Mono', 'font-size="14"')
        File.write('font.yml', "font: { family: Own, italic_family: Own Slanted, size: 20 }\nlines:\n  - output: a\n")
        expect(shellfie('generate', 'font.yml', '--font', 'My Mono', '-o', '-', '--format', 'svg')[1]).to include('font-family="My Mono', 'font-size="20"')
        expect(shellfie('generate', 'ok.yml', '-o', 'big.svg', '--font-size', '30', '--quiet').first).to eq(0)
        expect(shape.call(File.read('big.svg'))[1]).to eq(30)
      end

      it 'highlights lines by their number in the whole output and keeps colors' do
        marked = lambda do |*options|
          svg = text("one\n\e[31mtwo\nthree\nfour\n\e[0mfive", *options, format: 'svg')
          selection = Regexp.escape(Shellfie::Themes::Registry.resolve(Shellfie::Config.new).colors[:selection])
          svg.scan(/<rect [^>]*fill="#{selection}"\/>\s*<text ([^>]*)>([^<]*)</).map { |attributes, words| [words, attributes[/fill="([^"]*)"/, 1]] }
        end
        red = marked.call('--highlight', '2').last.last

        expect(marked.call('--highlight', '1,3-4').map(&:first)).to eq(%w[one three four])
        expect(marked.call('--highlight', '1,3-4').map { |_words, color| color == red }).to eq([false, true, true])
        expect(marked.call('--highlight', '1,2,4', '--head', '1', '--tail', '2', '--command', 'x').map(&:first)).to eq(%w[one four])
        expect(marked.call('--highlight', '/^THREE|O$/i')).to eq([['two', red], ['three', red]])
        expect(text("1\n2\n3", '--highlight', '2')).to eq("1\n2\n3\n")
      end

      it 'shows another prompt in front of the command' do
        expect(text("a\n", '--command', 'ls', '--prompt', '% ')).to eq("% ls\na\n")
      end

      it 'numbers the lines of the whole output without moving their text' do
        expect(text("a\tb\n10%\r20%\n\nd\n", '--line-numbers', '--command', 'x')).to eq("$ x\n1  a       b\n2  20%\n3  \n4  d\n")
        numbers = (1..12).map { |number| "line #{number}\n" }.join
        expect(text(numbers, '--line-numbers', '--head', '1', '--tail', '2'))
          .to eq(" 1  line 1\n... 9 lines omitted ...\n11  line 11\n12  line 12\n")
        expect(text(numbers, '--line-numbers', '--tail', '1')).to eq("... 11 lines omitted ...\n12  line 12\n")

        svg = text("\e[31mred\nstill red", '--line-numbers', '--highlight', '2', format: 'svg')
        colors = svg.scan(/<text ([^>]*)>([^<]*)</).to_h { |attributes, words| [words.strip, attributes[/fill="([^"]*)"/, 1]] }
        expect(colors['still red']).to eq(colors['red'])
        expect(colors['2']).not_to eq(colors['red'])
      end

      it 'keeps the first and last lines and their colors' do
        numbers = "1\n2\n3\n4\n5\n"
        expect(text(numbers, '--head', '2')).to eq("1\n2\n... 3 lines omitted ...\n")
        expect(text(numbers, '--tail', '2')).to eq("... 3 lines omitted ...\n4\n5\n")
        expect(text(numbers, '--head', '1', '--tail', '3', '--command', 'seq 5')).to eq("$ seq 5\n1\n... 1 line omitted ...\n3\n4\n5\n")
        expect(text(numbers, '--head', '2', '--tail', '3')).to eq(numbers)

        colored = text("\e[31m1\n2\e[1m\n3\n\e[0m4", '--tail', '2', format: 'svg')
        plain = text("1\n2\n\e[1;31m3\e[0m\n4", '--tail', '2', format: 'svg')
        expect(colored).to eq(plain)
        [70_000, 4_000].each do |count|
          File.write('long.log', "line\n" * count)
          expect(shellfie('generate', 'long.log', '--text', '-o', 'x.svg').last).to end_with("; shorten the output with --head or --tail\n")
        end
        expect(text("#{"\e[32mok\e[39m\n" * 25_000}end", '--tail', '1')).to eq("... 25000 lines omitted ...\nend\n")
      end

      it 'reads standard input and shows a command and a title' do
        original = $stdin
        $stdin = StringIO.new("a\nb\n")
        args = ['-', '--text', '--command', 'ls "x"', '--title', 'My <files>', '--color-scheme', 'nord', '-o', 'new.svg', '--quiet']
        expect(shellfie('generate', *args)).to eq([0, '', ''])
        page = File.read('new.svg')
        expect(page).to include('My &lt;files&gt;', '$ ls &quot;x&quot;', '#2e3440')

        $stdin = StringIO.new('')
        expect(shellfie('generate', '-', '--text', '--command', 'true', '-o', '-', '--format', 'txt')).to eq([0, "$ true\n", ''])
        $stdin = StringIO.new("\n")
        expect(shellfie('generate', '-', '--text', '-o', 'big.svg')).to eq([1, '', "Error: There is no text to render\n"])
        log = "#{'x' * 99}\n" * 11_000
        $stdin = StringIO.new("#{log}last\n")
        expect(shellfie('generate', '-', '--text', '-o', 'big.svg'))
          .to eq([1, '', "Error: Text is too large (max 1048576 bytes); shorten the output with --head or --tail\n"])
        $stdin = StringIO.new("#{log}last\n")
        expect(shellfie('generate', '-', '--text', '--tail', '1', '-o', '-', '--format', 'txt')).to eq([0, "... 11000 lines omitted ...\nlast\n", ''])
      ensure
        $stdin = original
      end
    end

    it 'chooses formats from the option, the extension, and the kind of configuration' do
      Dir.mkdir('seq')
      {
        %w[ok.yml] => %w[png ./ok.png], %w[anim.yml] => %w[gif ./anim.gif], %w[ok.yml --animate] => %w[gif ./ok.gif],
        %w[ok.yml -o out/] => %w[png out/ok.png], %w[anim.yml -o out/] => %w[gif out/anim.gif],
        %w[ok.yml -o noext] => %w[png noext], %w[anim.yml -o noext] => %w[gif noext],
        %w[ok.yml -o x.WEBP] => %w[webp x.WEBP], %w[anim.yml -o x.webp] => %w[webp x.webp],
        %w[ok.yml -o x.png --format svg-raster] => %w[svg-raster x.png],
        %w[anim.yml -o . --format gif] => %w[gif ./anim.gif],
        %w[anim.yml -o seq --format png-sequence] => %w[png-sequence seq]
      }.each do |args, expected|
        cli = described_class.new(['generate', *args, '--force'])
        written = nil
        allow(cli).to receive(:write_rendered_output) { |_, path, **options| written = [options[:format], path] }
        cli.run
        expect(written).to eq(expected), args.join(' ')
      end
    end

    it 'passes every option to the renderer' do
      rendered = lambda do |*args|
        config = options = nil
        animated = args.include?('--animate')
        fake = double
        allow(fake).to receive(animated ? :generate : :render) do |path, **values|
          options = values
          path
        end
        allow(animated ? Shellfie::Animation::Generator : Shellfie::Renderer).to receive(:new) do |value|
          config = value
          fake
        end
        shellfie('generate', 'ok.yml', *args, '--force', '--quiet')
        [config, options]
      end

      [[], ['--animate']].each do |mode|
        expect(rendered.call(*mode).last).to include(scale: 1, shadow: true, transparent: false, io: nil)
        expect(rendered.call(*mode, '--scale', '3', '--no-shadow', '--transparent').last)
          .to include(scale: 3, shadow: false, transparent: true)
      end

      config, = rendered.call(*%w[--preset ogp --overflow scroll --no-wrap --no-header --theme ubuntu --color-scheme nord])
      expect(config.window).to include(width: 1200, height: 630, exact_size: true, overflow: 'scroll', wrap: false)
      expect([config.headless, config.theme, config.color_scheme]).to eq([true, 'ubuntu', 'nord'])
      config, = rendered.call(*%w[--margin 0 --background FF7a18,#fff])
      expect(config.window).to include(margin: 0, background_gradient: %w[#FF7a18 #fff])
      expect(rendered.call(*%w[--background 123456]).first.window).to include(margin: nil, background_gradient: %w[#123456 #123456])
      config, = rendered.call(*%w[--animate --wrap --width 640 --exact-size --typing-rate 40 --framerate 24
                                  --playback-speed 1.5 --seed 7])
      expect(config.window).to include(width: 640, exact_size: true, wrap: true)
      expect(config.animation).to include(typing_speed: 25, framerate: 24, playback_speed: 1.5, seed: 7)
      expect(config.lines.map(&:output)).to eq(['still'])
    end

    it 'writes every output, and none when one of them cannot be written' do
      expect(shellfie('generate', 'ok.yml', '-o', 'new.svg', '-o', '{name}.txt')).to eq([0, '', "Generated: new.svg\nGenerated: ok.txt\n"])
      expect(File.read('ok.txt')).to eq("still\n")
      expect(shellfie('generate', 'ok.yml', '-o', 'other.svg', '-o', 'new.svg')).to match([5, '', include('already exists: new.svg')])
      expect(shellfie('generate', 'ok.yml', '-o', 'other.svg', '-o', './other.svg')).to match([1, '', include('same output: other.svg')])
      expect(File).not_to exist('other.svg')
    end

    it 'warns about unknown fonts, and once about characters that no font can draw' do
      allow(Shellfie::DependencyChecker).to receive(:ensure_imagemagick)
      missing = ["\u{10ffff}", 'é', *%w[1 2 3 4]]
      unknown = false
      allow(Shellfie::Renderer).to receive(:new) do
        double(render: 'new.png', font_resolver: double(unknown?: unknown), font_details: { regular: { name: 'Menlo' } }).tap { missing.each { |character| Shellfie::Rendering::FontResolver.report_missing("#{character}\u{f8ff}") } }
      end
      expect(shellfie('generate', 'ok.yml', '-o', 'new.png')).to eq(
        [0, '', "Generated: new.png\nWarning: no installed font can draw U+10FFFF U+F8FF, U+00E9 U+F8FF, U+0031 U+F8FF, " \
                "U+0032 U+F8FF, U+0033 U+F8FF, 1 more; icons need a Nerd Font\n"]
      )
      expect(shellfie('generate', 'ok.yml', '-o', 'new.png')).to eq([0, '', "Generated: new.png\n"])
      unknown = true
      File.write('font.yml', "font: { family: Hack }\nlines:\n  - output: a\n")
      expect(shellfie('generate', 'font.yml', '-o', 'new.png'))
        .to eq([0, '', "Generated: new.png\nWarning: font not found: Hack; used Menlo instead\n"])
    end

    it 'checks outputs without replacing them' do
      shellfie('generate', 'ok.yml', '-o', 'new.svg')
      expect(shellfie('generate', 'ok.yml', '-o', 'new.svg', '--check')).to eq([0, '', "Current: new.svg\n"])
      expect(shellfie('generate', 'ok.yml', '-o', 'new.svg', '--check', '--quiet')).to eq([0, '', ''])
      expect(shellfie('generate', 'ok.yml', '-o', 'new.svg', '--check', '--no-shadow'))
        .to eq([2, '', "Error: Generated output is stale: new.svg\n"])
    end

    it 'renders the remaining inputs in parallel when one fails' do
      File.write('bad.yml', "limits: {max_pixels: 1}\nlines:\n  - output: big\n")
      status, _, messages = shellfie(*%w[generate bad.yml ok.yml anim.yml -o out/ --format svg --jobs 2])
      expect(status).not_to eq(0)
      expect(messages).to include('Error: ', 'Generated: out/ok.svg', 'Generated: out/anim.svg')
      expect(Dir.children('out')).to contain_exactly('ok.svg', 'anim.svg')
    end

    it 'writes manifests in input order' do
      expect(shellfie('generate', 'ok.yml', '-o', 'one.svg', '--manifest', 'm/one.json').last)
        .to eq("Generated: one.svg\nManifest: m/one.json\n")
      expect(JSON.parse(File.read('m/one.json'))).to include('output' => 'one.svg', 'format' => 'svg')

      args = %w[generate ok.yml anim.yml -o out/ --format svg --jobs 2 --manifest m/one.json --quiet]
      expect(shellfie(*args)).to match([5, '', include('already exists: m/one.json')])
      expect(shellfie(*args, '--force')).to eq([0, '', ''])
      expect(JSON.parse(File.read('m/one.json')).map { |entry| entry['output'] }).to eq(%w[out/ok.svg out/anim.svg])
    end

    it 'checks only the tools that the outputs need' do
      allow(Shellfie::DependencyChecker).to receive(:ensure_imagemagick).and_raise(Shellfie::DependencyError, 'no ImageMagick')
      allow(Shellfie::DependencyChecker).to receive(:ensure_ffmpeg).and_raise(Shellfie::DependencyError, 'no ffmpeg')

      %w[svg html txt ansi json cast].each do |format|
        expect(shellfie('generate', 'ok.yml', '--format', format).first).to eq(0), format
      end
      expect(shellfie('generate', 'ok.yml', '-o', 'x.png')).to eq([4, '', "Error: no ImageMagick\n"])
      allow(Shellfie::DependencyChecker).to receive(:ensure_imagemagick)
      expect(shellfie('generate', 'anim.yml', '-o', 'x.webm')).to eq([4, '', "Error: no ffmpeg\n"])
    end
  end

  describe 'validate and inspect' do
    before { File.write('session.yml', "version: 2\nsteps:\n  - run: ls\noutputs:\n  - path: a.svg\n  - path: b.txt\n") }

    it 'warns about color codes that YAML keeps as text' do
      warning = ->(code) { "Warning: #{code} is shown as text; write \"\\e[...m\" in double quotes for colors\n" }
      File.write('text.yml', "lines:\n  - output: |-\n      \\e[1;32mgreen\\e[0m\n")
      File.write('prompt.yml', "frames:\n  - prompt: '\\033[31m$ '\n    type: ls\n")
      File.write('fine.yml', "lines:\n  - prompt: \"\\e[32m$ \"\n    command: printf '\\e[31mred'\n  - output: 'a\\e[b'\n")

      expect(shellfie('validate', 'text.yml')).to match([0, include('valid'), warning.call('\e[1;32m')])
      expect(shellfie('generate', 'text.yml', '-o', '-', '--format', 'txt')).to eq([0, "\\e[1;32mgreen\\e[0m\n", warning.call('\e[1;32m')])
      expect(shellfie('generate', 'text.yml', '-o', '-', '--format', 'txt', '--quiet')[2]).to eq('')
      expect(shellfie('validate', 'prompt.yml')[2]).to eq(warning.call('\033[31m'))
      expect(shellfie('validate', 'fine.yml')[2]).to eq('')
    end

    it 'summarizes valid files' do
      expect(shellfie('validate', 'ok.yml')[1])
        .to match(/valid\n  Theme: macos\n.*Mode: static\n  Lines: 1\n  Estimated size: \d+x\d+\n  Logical size: 600x\d+ @1x\n\z/m)
      expect(shellfie('validate', 'anim.yml')[1])
        .to match(/Mode: animated\n  Source frames: 1\n  Estimated render frames: 2\n  Estimated size/)
      expect(shellfie('validate', 'session.yml'))
        .to eq([0, "✓ Session configuration is valid\n  Steps: 1\n  Outputs: 2\n", ''])
      expect(shellfie('inspect', 'ok.yml')[1]).to match(/Mode: static\n  Lines: 1\n  Frames: 0\n.*ambiguous=1\)\n  Font regular: /m)
      expect(shellfie('inspect', 'anim.yml')[1]).to include("Mode: animated\n  Lines: 0\n  Frames: 1\n")
      expect(shellfie('inspect', 'session.yml')[1])
        .to match(/\ASession:\n  Version: 2\n  Mode: \w+\n  Terminal: \d+x\d+ \(.+\)\n  Steps: 1\n  Outputs: 2\n\z/)
    end

    it 'reports machine-readable results' do
      json = ->(*args) { JSON.parse(shellfie(*args)[1], symbolize_names: true) }

      expect(json.call('validate', 'ok.yml', '--format', 'json'))
        .to eq(version: 1, valid: true, path: 'ok.yml', details: { version: 1, theme: 'macos', mode: 'static' }, errors: [])
      expect(json.call('validate', 'anim.yml', '--format', 'json')[:details][:mode]).to eq('animated')
      expect(json.call('validate', 'session.yml', '--format', 'json'))
        .to include(valid: true, details: { version: 2, steps: 1, outputs: 2 })
      expect(json.call('validate', 'none.yml', '--format', 'json'))
        .to include(valid: false, path: 'none.yml', errors: [{ path: 'none.yml', message: include('not found') }])
      results = ->(*args) { json.call('validate', *args, '--format', 'sarif')[:runs][0][:results] }
      expect(results.call('ok.yml')).to eq([])
      expect(results.call('none.yml')).to match(
        [{ level: 'error', message: { text: include('not found') },
           locations: [{ physicalLocation: { artifactLocation: { uri: 'none.yml' } } }] }]
      )
      expect(results.call.first).to include(locations: [])
      expect(json.call('inspect', 'session.yml', '--json'))
        .to include(steps: 1, outputs: [include(path: 'a.svg'), include(path: 'b.txt')])
      expect(json.call('inspect', 'ok.yml', '--json')).to include(theme: 'macos', unicode: include(ambiguous_width: 1))
    end

    it 'writes JUnit reports with escaped text' do
      File.write('a&b.yml', "theme: '<x>'\n")
      report = '<testsuite name="shellfie validate" tests="1" failures="0"><testcase name="ok.yml"></testcase></testsuite>'
      expect(shellfie('validate', 'ok.yml', '--format', 'junit')).to eq([0, "#{report}\n", ''])
      expect(shellfie('validate', 'a&b.yml', '--format', 'junit'))
        .to match([2, include('failures="1"', 'name="a&amp;b.yml"', '<failure message="', '&lt;x&gt;'), ''])
      expect(shellfie('validate', '--format', 'junit'))
        .to match([1, include('name="configuration"', 'Input file is required'), ''])
    end

    it 'reports every file' do
      File.write('syntax.yml', "version: 1\ntitle: \"a\n")
      files = %w[ok.yml syntax.yml session.yml none.yml]
      status, output, errors = shellfie('validate', *files)
      expect([status, output]).to eq([2, "✓ ok.yml\n✓ session.yml\n"])
      expect(errors).to match(/\AError: syntax\.yml:\d:\d+: Invalid YAML syntax: .+\nError: .*not found: none\.yml\n\z/)

      report = JSON.parse(shellfie('validate', *files, '--format', 'json')[1], symbolize_names: true)
      expect(report).to include(version: 1, valid: false)
      expect(report[:files].map { |file| file.values_at(:path, :valid) }).to eq(files.zip([true, false, true, false]))
      sarif = JSON.parse(shellfie('validate', *files, '--format', 'sarif')[1], symbolize_names: true)
      expect(sarif[:runs][0][:results].size).to eq(2)
      expect(shellfie('validate', *files, '--format', 'junit')[1]).to include('tests="4" failures="2"', 'name="none.yml"><failure')
    end

    it 'reports the location of errors, also in included files' do
      File.write('part.yml', "title: a\nwindow:\n  widht: 3\n")
      File.write('main.yml', "version: 1\ninclude: part.yml\nlines: []\n")
      { 'part.yml' => 'part.yml', 'main.yml' => 'part.yml' }.each do |file, path|
        report = JSON.parse(shellfie('validate', file, '--format', 'json')[1], symbolize_names: true)
        expect(report[:errors]).to match([{ path: path, line: 3, column: 3, message: /part\.yml:3:3: Unknown window/ }])
        sarif = JSON.parse(shellfie('validate', file, '--format', 'sarif')[1], symbolize_names: true)
        expect(sarif[:runs][0][:results]).to match(
          [{ level: 'error', message: { text: /\AUnknown window/ },
             locations: [{ physicalLocation: { artifactLocation: { uri: path }, region: { startLine: 3, startColumn: 3 } } }] }]
        )
      end
    end

    it 'names the included file with a YAML syntax error' do
      File.write('broken.yml', "title: \"a\n")
      File.write('render.yml', "version: 1\ninclude: broken.yml\nlines: []\n")
      File.write('steps.yml', "version: 2\ninclude: broken.yml\nsteps: []\n")

      %w[render.yml steps.yml].each do |file|
        expect(shellfie('validate', file)).to match([2, '', /broken\.yml:\d:\d+: Invalid YAML syntax: /])
      end
    end

    it 'reports mistakes on the command line as text' do
      expect(shellfie('validate', 'ok.yml', '--format', 'xml'))
        .to eq([2, '', "Error: validation format must be text, json, sarif, or junit\n"])
      expect(shellfie('validate')).to eq([1, '', "Error: Input file is required\n"])
      expect(shellfie('inspect')).to eq([1, '', "Error: Input file is required\n"])
      expect(shellfie('nope')).to eq([1, '', "Unknown command: nope\nRun 'shellfie help' for usage information.\n"])
      expect(shellfie('generat')[2]).to start_with("Unknown command: generat (did you mean generate?)\n")
    end
  end

  describe 'authoring commands' do
    it 'reports mistakes without writing anything' do
      File.write('old.yml', 'keep')
      {
        %w[new] => [1, 'Output path is required'],
        %w[new x.yml --template nope] => [2, 'unknown template: nope'],
        %w[new old.yml] => [5, 'already exists: old.yml'],
        %w[format] => [1, 'Configuration file is required'],
        %w[format ok.yml --check] => [2, 'not formatted: ok.yml'],
        %w[compile] => [1, 'Configuration file is required'],
        %w[compile ok.yml --format xml] => [2, 'compile format must be json or yaml'],
        %w[schema 3] => [2, 'schema version must be 1 or 2'],
        %w[schema x] => [2, 'schema version must be 1 or 2'],
        %w[watch ok.yml] => [1, 'Input and -o output are required'],
        %w[watch -o x.svg] => [1, 'Input and -o output are required'],
        %w[watch ok.yml -o x.svg --interval 0] => [2, 'interval must be positive'],
        %w[watch ok.yml -o x.svg --check] => [1, '--check cannot be combined with watch']
      }.each do |args, (status, message)|
        expect(shellfie(*args)).to match([status, '', include(message)]), args.join(' ')
      end
      expect(Dir.children('.')).to contain_exactly('ok.yml', 'anim.yml', 'old.yml')
      expect(File.read('old.yml')).to eq('keep')
    end

    it 'creates, formats, and compiles files' do
      expect(shellfie('new', 'a/b/x.yml')).to eq([0, "Created: a/b/x.yml\n", ''])
      expect(shellfie('new', 'a/b/x.yml', '--force').first).to eq(0)

      expect(shellfie('format', 'ok.yml')).to eq([0, "Formatted: ok.yml\n", ''])
      expect(File.binread('ok.yml')).to eq("---\nlines:\n- output: still\n")
      expect(shellfie('format', 'ok.yml')).to eq([0, "Unchanged: ok.yml\n", ''])

      File.write('session.yml', "version: 2\nsteps:\n  - run: ls\n")
      expect(JSON.parse(shellfie('compile', 'ok.yml')[1]))
        .to include('version' => 1, 'lines' => [include('output' => 'still')])
      expect(JSON.parse(shellfie('compile', 'session.yml')[1])).to include('version' => 2, 'steps' => [include('run' => 'ls')])
      expect(shellfie('compile', 'ok.yml', '--format', 'yaml')[1]).to start_with("---\n").and include('still')
      expect(shellfie('schema')[1]).to eq(shellfie('schema', '1')[1])
      expect(shellfie('schema')[1]).not_to eq(shellfie('schema', '2')[1])
      expect(shellfie('completion')[1]).to eq(shellfie('completion', 'bash')[1])
    end

    it 'keeps the permissions of formatted files' do
      skip 'Windows has no POSIX permissions' if Gem.win_platform?

      File.chmod(0o640, 'ok.yml')
      shellfie('format', 'ok.yml')
      expect(File.stat('ok.yml').mode & 0o777).to eq(0o640)
    end

    it 'finds comments next to every kind of text' do
      {
        "a: 1 # note\n" => 1, "# note\n" => 1, "a: |\n  # text\n# note\nb: 1\n" => 3, "a: 'one\n  # two'\nb: 2 # note\n" => 3,
        "a: '#x'\nb: \"y # z\"\nc: x#y\n" => nil, "a: >\n  # text\n  more\n" => nil
      }.each do |content, line|
        expect(described_class.new([]).send(:comment_line, content)).to eq(line), content.inspect
      end
    end
  end

  it 'exits with 4 when a doctor check fails' do
    checks = [{ name: 'Ruby', detail: '3', ok: true }, { name: 'Fonts', detail: '0', ok: false }]
    allow(Shellfie::DependencyChecker).to receive(:doctor).and_return(checks, checks.take(1))
    expect(shellfie('doctor')).to eq([4, "ok   Ruby: 3\nfail Fonts: 0\n", ''])
    expect(shellfie('doctor')).to eq([0, "ok   Ruby: 3\n", ''])
  end
end
