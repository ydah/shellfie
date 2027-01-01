# frozen_string_literal: true

require_relative 'base'
require_relative 'macos'
require_relative 'ubuntu'
require_relative 'windows_terminal'
require_relative 'headless_registry'
require_relative 'data'

module Shellfie
  module Themes
    module Registry
      WINDOW_THEMES = {
        'macos' => MacOS,
        'ubuntu' => Ubuntu,
        'windows' => WindowsTerminal
      }.freeze

      COLOR_SCHEMES = {
        'dracula' => {
          background: '#282a36',
          foreground: '#f8f8f2',
          black: '#21222c',
          red: '#ff5555',
          green: '#50fa7b',
          yellow: '#f1fa8c',
          blue: '#6272a4',
          magenta: '#ff79c6',
          cyan: '#8be9fd',
          white: '#f8f8f2',
          bright_black: '#6272a4',
          bright_red: '#ff6e6e',
          bright_green: '#69ff94',
          bright_yellow: '#ffffa5',
          bright_blue: '#d6acff',
          bright_magenta: '#ff92df',
          bright_cyan: '#a4ffff',
          bright_white: '#ffffff'
        },
        'one_dark' => {
          background: '#282c34',
          foreground: '#abb2bf',
          black: '#3f4451',
          red: '#e06c75',
          green: '#98c379',
          yellow: '#e5c07b',
          blue: '#61afef',
          magenta: '#c678dd',
          cyan: '#56b6c2',
          white: '#abb2bf',
          bright_black: '#5c6370',
          bright_red: '#e06c75',
          bright_green: '#98c379',
          bright_yellow: '#e5c07b',
          bright_blue: '#61afef',
          bright_magenta: '#c678dd',
          bright_cyan: '#56b6c2',
          bright_white: '#ffffff'
        },
        'solarized_dark' => {
          background: '#002b36',
          foreground: '#839496',
          black: '#073642',
          red: '#dc322f',
          green: '#859900',
          yellow: '#b58900',
          blue: '#268bd2',
          magenta: '#d33682',
          cyan: '#2aa198',
          white: '#eee8d5',
          bright_black: '#586e75',
          bright_red: '#cb4b16',
          bright_green: '#586e75',
          bright_yellow: '#657b83',
          bright_blue: '#839496',
          bright_magenta: '#6c71c4',
          bright_cyan: '#93a1a1',
          bright_white: '#fdf6e3'
        },
        'catppuccin_mocha' => {
          background: '#1e1e2e',
          foreground: '#cdd6f4',
          black: '#45475a',
          red: '#f38ba8',
          green: '#a6e3a1',
          yellow: '#f9e2af',
          blue: '#89b4fa',
          magenta: '#cba6f7',
          cyan: '#94e2d5',
          white: '#bac2de',
          bright_black: '#585b70',
          bright_red: '#f38ba8',
          bright_green: '#a6e3a1',
          bright_yellow: '#f9e2af',
          bright_blue: '#89b4fa',
          bright_magenta: '#cba6f7',
          bright_cyan: '#94e2d5',
          bright_white: '#cdd6f4'
        },
        'nord' => {
          background: '#2e3440',
          foreground: '#d8dee9',
          black: '#3b4252',
          red: '#bf616a',
          green: '#a3be8c',
          yellow: '#ebcb8b',
          blue: '#81a1c1',
          magenta: '#b48ead',
          cyan: '#88c0d0',
          white: '#e5e9f0',
          bright_black: '#4c566a',
          bright_red: '#bf616a',
          bright_green: '#a3be8c',
          bright_yellow: '#ebcb8b',
          bright_blue: '#81a1c1',
          bright_magenta: '#b48ead',
          bright_cyan: '#8fbcbb',
          bright_white: '#eceff4'
        },
        'gruvbox_dark' => {
          background: '#282828',
          foreground: '#ebdbb2',
          black: '#282828',
          red: '#cc241d',
          green: '#98971a',
          yellow: '#d79921',
          blue: '#458588',
          magenta: '#b16286',
          cyan: '#689d6a',
          white: '#a89984',
          bright_black: '#928374',
          bright_red: '#fb4934',
          bright_green: '#b8bb26',
          bright_yellow: '#fabd2f',
          bright_blue: '#83a598',
          bright_magenta: '#d3869b',
          bright_cyan: '#8ec07c',
          bright_white: '#ebdbb2'
        },
        'tokyo_night' => {
          background: '#1a1b26',
          foreground: '#c0caf5',
          black: '#15161e',
          red: '#f7768e',
          green: '#9ece6a',
          yellow: '#e0af68',
          blue: '#7aa2f7',
          magenta: '#bb9af7',
          cyan: '#7dcfff',
          white: '#a9b1d6',
          bright_black: '#414868',
          bright_red: '#f7768e',
          bright_green: '#9ece6a',
          bright_yellow: '#e0af68',
          bright_blue: '#7aa2f7',
          bright_magenta: '#bb9af7',
          bright_cyan: '#7dcfff',
          bright_white: '#c0caf5'
        },
        'solarized_light' => {
          background: '#fdf6e3',
          foreground: '#657b83',
          black: '#073642',
          red: '#dc322f',
          green: '#859900',
          yellow: '#b58900',
          blue: '#268bd2',
          magenta: '#d33682',
          cyan: '#2aa198',
          white: '#eee8d5',
          bright_black: '#002b36',
          bright_red: '#cb4b16',
          bright_green: '#586e75',
          bright_yellow: '#657b83',
          bright_blue: '#839496',
          bright_magenta: '#6c71c4',
          bright_cyan: '#93a1a1',
          bright_white: '#fdf6e3',
          title_bar: '#eee8d5',
          title_text: '#586e75',
          title_bar_border: '#d9d2c2',
          border: '#d9d2c2',
          selection: '#eee8d5'
        },
        'github_light' => {
          background: '#ffffff',
          foreground: '#24292f',
          black: '#24292f',
          red: '#cf222e',
          green: '#116329',
          yellow: '#4d2d00',
          blue: '#0969da',
          magenta: '#8250df',
          cyan: '#1b7c83',
          white: '#6e7781',
          bright_black: '#57606a',
          bright_red: '#a40e26',
          bright_green: '#1a7f37',
          bright_yellow: '#633c01',
          bright_blue: '#218bff',
          bright_magenta: '#a475f9',
          bright_cyan: '#3192aa',
          bright_white: '#8c959f',
          title_bar: '#f6f8fa',
          title_text: '#24292f',
          title_bar_border: '#d0d7de',
          border: '#d0d7de',
          selection: '#ddf4ff'
        },
        'rose_pine' => {
          background: '#191724',
          foreground: '#e0def4',
          black: '#26233a',
          red: '#eb6f92',
          green: '#31748f',
          yellow: '#f6c177',
          blue: '#9ccfd8',
          magenta: '#c4a7e7',
          cyan: '#ebbcba',
          white: '#e0def4',
          bright_black: '#6e6a86',
          bright_red: '#eb6f92',
          bright_green: '#31748f',
          bright_yellow: '#f6c177',
          bright_blue: '#9ccfd8',
          bright_magenta: '#c4a7e7',
          bright_cyan: '#ebbcba',
          bright_white: '#e0def4'
        },
        'catppuccin_latte' => {
          background: '#eff1f5',
          foreground: '#4c4f69',
          black: '#5c5f77',
          red: '#d20f39',
          green: '#40a02b',
          yellow: '#df8e1d',
          blue: '#1e66f5',
          magenta: '#ea76cb',
          cyan: '#179299',
          white: '#acb0be',
          bright_black: '#6c6f85',
          bright_red: '#d20f39',
          bright_green: '#40a02b',
          bright_yellow: '#df8e1d',
          bright_blue: '#1e66f5',
          bright_magenta: '#ea76cb',
          bright_cyan: '#179299',
          bright_white: '#bcc0cc',
          title_bar: '#e6e9ef',
          title_text: '#4c4f69',
          title_bar_border: '#ccd0da',
          border: '#ccd0da',
          selection: '#ccd0da'
        },
        'gruvbox_light' => {
          background: '#fbf1c7',
          foreground: '#3c3836',
          black: '#fbf1c7',
          red: '#cc241d',
          green: '#98971a',
          yellow: '#d79921',
          blue: '#458588',
          magenta: '#b16286',
          cyan: '#689d6a',
          white: '#7c6f64',
          bright_black: '#928374',
          bright_red: '#9d0006',
          bright_green: '#79740e',
          bright_yellow: '#b57614',
          bright_blue: '#076678',
          bright_magenta: '#8f3f71',
          bright_cyan: '#427b58',
          bright_white: '#3c3836',
          title_bar: '#ebdbb2',
          title_text: '#3c3836',
          title_bar_border: '#d5c4a1',
          border: '#d5c4a1',
          selection: '#ebdbb2'
        }
      }.freeze

      class << self
        def resolve(config, color_scheme: config.color_scheme)
          base_name = config.theme == 'custom' ? (config.window_theme || 'macos') : (config.window_theme || config.theme)
          base_theme = fetch_window_theme(base_name).new
          colors = scheme_colors(color_scheme).merge(config.colors)

          theme = Data.from_theme(
            base_theme,
            name: config.theme,
            colors: colors,
            window_decoration: config.window_decoration,
            font: font_overrides(config)
          )
          config.headless ? HeadlessRegistry.apply(theme) : theme
        end

        # A configuration with only a size would replace the font of the theme with the default font.
        # Italic text of another family must not keep the font of the theme.
        def font_with(overrides, **values)
          font = resolve(Config.new(values)).font
          overrides[:family] ? font.merge(italic_family: nil, **overrides) : font.merge(overrides)
        end

        def valid_theme?(name)
          name == 'custom' || WINDOW_THEMES.key?(name)
        end

        def valid_window_theme?(name)
          WINDOW_THEMES.key?(name)
        end

        def valid_color_scheme?(name)
          name.nil? || COLOR_SCHEMES.key?(name)
        end

        def available_themes
          (WINDOW_THEMES.keys + ['custom']).sort
        end

        def available_window_themes
          WINDOW_THEMES.keys.sort
        end

        def available_color_schemes
          COLOR_SCHEMES.keys.sort
        end

        private

        def fetch_window_theme(name)
          WINDOW_THEMES.fetch(name) do
            raise ValidationError, "Invalid theme '#{name}'\n  → Available themes: #{available_themes.join(', ')}"
          end
        end

        def scheme_colors(name)
          return {} unless name

          COLOR_SCHEMES.fetch(name)
        end

        def font_overrides(config)
          config.font == Config::DEFAULTS[:font] ? {} : config.font
        end
      end
    end
  end
end
