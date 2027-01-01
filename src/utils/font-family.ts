import getSystem from './get-system'

export const EMOJI_FONT_FAMILY =
  getSystem() === 'windows'
    ? '"Apple Color Emoji", twemoji mozilla'
    : '"Apple Color Emoji"'

export const MONACO_FONT_FAMILY = [
  'Fira Code',
  'JetBrains Mono',
  'Roboto Mono',
  '"Source Code Pro"',
  'Consolas',
  'Menlo',
  'Monaco',
  'monospace',
  '"Courier New"',
  EMOJI_FONT_FAMILY,
].join(', ')
