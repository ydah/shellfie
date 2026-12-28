# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/rendering/html_renderer'

RSpec.describe Shellfie::Rendering::HTMLRenderer do
  def html(**options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.html')
      Shellfie.render(Shellfie::Config.new(title: 'a <b> & "c"', **options), output: path)
      File.binread(path).force_encoding(Encoding::UTF_8)
    end
  end

  it 'embeds the image with a transcript and an escaped title' do
    page = html(lines: [Shellfie::Line.new(prompt: '$ ', command: 'cat <x>', output: "\e[31m日本\e[0m & co\n\nend")])

    expect(page).to start_with("<!doctype html>\n").and include('<title>a &lt;b&gt; &amp; &quot;c&quot;</title>')
    expect(page).to include('<main aria-label="a &lt;b&gt; &amp; &quot;c&quot;"><svg xmlns=')
    expect(page).not_to include('<?xml', "\r")
    expect(page[%r{<pre class="transcript">(.*)</pre>}m, 1]).to eq("$ cat &lt;x&gt;\n日本 &amp; co\n\nend")
  end

  it 'embeds animations with the last frame as the transcript' do
    page = html(animation: { loop_count: 3 }, frames: [Shellfie::Frame.new(output: 'one', delay: 10), Shellfie::Frame.new(output: 'two')])

    expect(page).to match(/<main [^>]*><svg .*step-end 3 both/m)
    expect(page).not_to include('<?xml')
    expect(page[%r{<pre class="transcript">(.*)</pre>}m, 1]).to eq("one\ntwo")
  end
end
