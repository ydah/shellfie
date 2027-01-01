# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/terminal/redaction'

RSpec.describe Shellfie::Terminal::Redaction do
  def redact(*texts, patterns: [/hunter2/, /秘密/, /token=\S+/])
    described_class.new(patterns).apply(texts)
  end

  it 'covers matches with asterisks of the same width, also across styles and parts of the output' do
    {
      ['a hunter2 b'] => ['a ******* b'],
      ["hun\e[1;31mter\e[K\e[0m2\r\n"] => ["***\e[1;31m***\e[K\e[0m*\r\n"],
      ['hun', '', 'ter', '2 ok'] => ['***', '', '***', '* ok'],
      ["hun\e[3", "1mter2"] => ['***', "\e[31m****"],
      ["hun\u009b1mter2"] => ["***\e[1m****"],
      ['極秘密。'] => ['極****。'],
      ["token=秘密 x\nhunter\n2"] => ["********** x\nhunter\n2"],
      ["hunter\e[2;1H2"] => ["hunter\e[2;1H2"],
      ["1%\rhunter2"] => ["1%\r*******"],
      ["\0hunter2\e"] => ["\0*******\e"]
    }.each { |texts, expected| expect(redact(*texts)).to eq(expected), texts.inspect }
  end

  it 'covers everything that overlapping patterns match' do
    expect(redact('abcdef', patterns: [/abcd/, /cdef/])).to eq(['******'])
  end

  it 'drops links and titles that match' do
    expect(redact("\e]0;hunter2\a\e]8;;http://h/hunter2\e\\link\e]8;;\e\\ \e]8;;http://h/\e\\ok\e]8;;\e\\"))
      .to eq(["link\e]8;;\e\\ \e]8;;http://h/\e\\ok\e]8;;\e\\"])
  end

  it 'redacts visible events and their screens, and knows which patterns matched nothing' do
    redaction = described_class.new([/hunter2/, /absent/])
    events = [{ text: 'hunt', delay: 1, screen: ['hunter2', '', 'x'] }, { text: 'no', visible: false }, { text: 'er2', delay: 2 }]

    expect(redaction.events(events)).to eq([{ text: '****', delay: 1, screen: ['*******', '', 'x'] }, { text: '', visible: false },
                                            { text: '***', delay: 2 }])
    expect(redaction.unused).to eq([/absent/])
    expect(redaction.events([])).to eq([])
  end
end
