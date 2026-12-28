# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Shellfie::CLI::OptionParser do
  it 'returns parsed options and leaves positional arguments' do
    args = ['config.yml', '--scale', '2', '--quiet']

    options = described_class.parse('generate', args)

    expect(options).to be_a(Shellfie::CLI::Options)
    expect(options.to_h).to include(scale: 2, quiet: true)
    expect(args).to eq(['config.yml'])
  end

  it 'overrides the configured color scheme from the command line' do
    Dir.mktmpdir do |dir|
      input = File.join(dir, 'terminal.yml')
      output = File.join(dir, 'terminal.svg')
      File.write(input, "version: 1\ncolor_scheme: dracula\nlines:\n  - output: ok\n")

      Shellfie::CLI.new(['generate', input, '--color-scheme', 'nord', '-o', output, '--quiet']).run

      expect(File.read(output)).to include('#2e3440')
      expect(File.read(output)).not_to include('#282a36')
    end
  end

  it 'builds help from the registered commands and generate options' do
    help = described_class.help

    expect(help).to include('Commands:', 'generate', 'Generate Options:', '--preset', '--jobs', 'Examples:')
  end
end
