# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'

RSpec.describe Shellfie do
  describe '.validate' do
    it 'returns true for valid configs' do
      allow(Shellfie::Parser).to receive(:parse).with('config.yml').and_return(Shellfie::Config.new(lines: []))

      expect(described_class.validate('config.yml')).to be true
    end
  end

  describe '.render' do
    it 'loads its renderers in one thread when several threads start rendering' do
      script = <<~'RUBY'
        loading = Queue.new
        TracePoint.new(:script_compiled) do |trace|
          loading << Thread.current if trace.instruction_sequence.path.include?('/lib/shellfie/')
        end.enable
        gate = Queue.new
        threads = Array.new(6) do |index|
          lines = { lines: [Shellfie::Line.new(output: 'ok')] }
          config = Shellfie::Config.new(index.even? ? lines : { frames: [Shellfie::Frame.new(output: 'ok')] })
          Thread.new { gate.pop; Shellfie.render(config, output: "#{index}.svg") }
        end
        gate.close
        threads.each(&:join)
        print Array.new(loading.size) { loading.pop }.uniq.size
      RUBY
      Dir.mktmpdir do |dir|
        library = File.expand_path('../../lib', __dir__)
        output, = Open3.capture2e(RbConfig.ruby, '-I', library, '-rshellfie', '-e', script, chdir: dir)
        expect(output).to eq('1')
        expect(Dir.children(dir).size).to eq(6)
      end
    end

    it 'renders static configs through Renderer' do
      config = Shellfie::Config.new(lines: [Shellfie::Line.new(output: 'test')])
      renderer = instance_double(Shellfie::Renderer)
      allow(Shellfie::Renderer).to receive(:new).with(config).and_return(renderer)
      allow(renderer).to receive(:render).and_return('out.png')

      expect(described_class.render(config, output: 'out.png')).to eq('out.png')
      expect(renderer).to have_received(:render).with('out.png', scale: 1, shadow: true, transparent: false,
                                                                 format: nil)
    end
  end
end
