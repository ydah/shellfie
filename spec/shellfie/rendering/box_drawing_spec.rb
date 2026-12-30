# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/rendering/box_drawing'

RSpec.describe Shellfie::Rendering::BoxDrawing do
  # Draws a character with "#" on a cell of 9 by 11 pixels.
  def draw(character, width: 9, height: 11, light: 1)
    rows = Array.new(height) { '.' * width }
    described_class.rectangles(character, width, height, light).each do |x, y, columns, lines|
      expect(x).to be_between(0, width - columns), character
      expect(y).to be_between(0, height - lines), character
      (y...(y + lines)).each { |row| rows[row][x, columns] = '#' * columns }
    end
    rows
  end

  it 'draws every arm up to the edge of the cell and leaves the other edges free' do
    # The arms of each character: up, right, down, left.
    { '─' => ' r l', '│' => 'u d ', '┌' => ' rd ', '┐' => '  dl', '└' => 'ur  ', '┘' => 'u  l', '├' => 'urd ', '┤' => 'u dl', '┬' => ' rdl',
      '┴' => 'ur l', '┼' => 'urdl', '┏' => ' rd ', '┛' => 'u  l', '╋' => 'urdl', '╔' => ' rd ', '╝' => 'u  l', '╠' => 'urd ', '╢' => 'u dl',
      '╤' => ' rdl', '╨' => 'ur l', '╬' => 'urdl', '╴' => '   l', '╵' => 'u   ', '╶' => ' r  ', '╷' => '  d ', '╼' => ' r l', '╿' => 'u d ' }
      .each do |character, arms|
        [[9, 11, 1], [8, 20, 1], [17, 40, 2], [26, 59, 3]].each do |width, height, light|
          rows = draw(character, width: width, height: height, light: light)
          edges = [rows.first, rows.map { |row| row[-1] }.join, rows.last, rows.map { |row| row[0] }.join]
          expect(edges.map { |edge| edge.include?('#') }).to eq(arms.chars.map { |arm| arm != ' ' }), "#{character} #{width}x#{height}"
        end
      end
  end

  it 'joins light, heavy, and double lines' do
    expect(draw('┼').values_at(0, 4, 5, 6)).to eq(['....#....', '....#....', '#########', '....#....'])
    expect(draw('╋').values_at(0, 5, 6)).to eq(['....##...', '#########', '#########'])
    expect(draw('╔')).to eq([
      '.........', '.........', '.........', '..#######', '..#......', '..#......', '..#......', '..#...###', '..#...#..', '..#...#..', '..#...#..'
    ])
    expect(draw('╬').values_at(0, 3, 4, 7)).to eq(['..#...#..', '###...###', '.........', '###...###'])
    expect(draw('╟').values_at(0, 5)).to eq(['..#...#..', '..#...###'])
    expect(draw('╫')[5]).to eq('#########')
    expect(draw('╒').values_at(2, 3, 5, 7)).to eq(['.........', '....#####', '....#....', '....#####'])
  end

  it 'fills the parts of the cell that blocks cover' do
    cell = ->(character) { draw(character, width: 8, height: 8) }
    expect(cell.call('█')).to eq(['########'] * 8)
    expect(cell.call('▃')).to eq((['........'] * 5) + (['########'] * 3))
    expect(cell.call('▎')).to eq(['##......'] * 8)
    expect(cell.call('▐')).to eq(['....####'] * 8)
    expect(cell.call('▀')).to eq((['########'] * 4) + (['........'] * 4))
    expect(cell.call('▜')).to eq((['########'] * 4) + (['....####'] * 4))
    expect(cell.call('▞')).to eq((['....####'] * 4) + (['####....'] * 4))
    expect(cell.call('▒')).to eq(['########'] * 8)
  end

  it 'spreads dashes and dots evenly over neighbouring cells' do
    expect(draw('┄')[5] * 2).to eq('##.##.##.##.##.##.')
    expect(draw('┈', width: 8)[5]).to eq('#.#.#.#.')
    expect(draw('╏', width: 5, height: 12)).to eq((['.....'] + (['..##.'] * 4) + ['.....']) * 2)
    expect(draw('⣇', width: 8, height: 16)).to eq((['........', '.##.....', '.##.....', '........'] * 3) + ['........', '.##..##.', '.##..##.', '........'])
    expect(draw("\u2800")).to eq(['.........'] * 11)
  end

  it 'joins the lines of neighbouring cells but keeps gaps and shades apart' do
    cells = ->(text) { text.chars.each_with_index.map { |char, index| { text: char, x: index * 8, y: 0, width: 8, height: 16 } } }
    expect(described_class.fills(cells.call('───'), 1)).to eq(nil => [[0, 7, 24, 1]])
    expect(described_class.fills(cells.call('│█ █'), 1)).to eq(nil => [[3, 0, 1, 16], [8, 0, 8, 16], [24, 0, 8, 16]])
    expect(described_class.fills(cells.call('░░▒'), 1)).to eq(0.25 => [[0, 0, 16, 16]], 0.5 => [[16, 0, 8, 16]])
  end

  it 'draws diagonals from corner to corner' do
    cell = { text: '╳', x: 10, y: 20, width: 8, height: 16 }
    expect(described_class.strokes([cell], 1)).to eq(['M 9.5,35.5 L 17.5,19.5 M 9.5,19.5 L 17.5,35.5'])
  end

  it 'draws all box, block, and braille characters and leaves others to the font' do
    expect([*0x2500..0x259f, *0x2800..0x28ff].map { |code| [code].pack('U') }).to all(satisfy { |character| described_class.shape?(character) })
    expect(described_class.shape?('a')).to be(false)
  end
end
