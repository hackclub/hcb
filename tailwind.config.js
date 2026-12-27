const plugin = require('tailwindcss/plugin')

/** @type {import('tailwindcss').Config} */
module.exports = {
  content: [
    './app/views/**/*.html.erb',
    // Request variants, e.g. the admin redesign's foo.html+sidebar.erb.
    './app/views/**/*.html+*.erb',
    './app/helpers/**/*.rb',
    './app/assets/stylesheets/**/*.css',
    './app/javascript/**/*.js',
  ],
  blocklist: ['container', 'border', 'bg-black'],
  corePlugins: {
    preflight: false,
  },
  theme: {
    fontFamily: {
      sans: [
        'system-ui',
        '-apple-system',
        'BlinkMacSystemFont',
        '"Segoe UI"',
        'Roboto',
        '"Fira Sans"',
        'Oxygen',
        'Ubuntu',
        '"Helvetica Neue"',
        'sans-serif',
      ],
      mono: [
        'ui-monospace',
        '"SFMono-Regular"',
        '"Roboto Mono"',
        'Menlo',
        'Consolas',
        'monospace',
      ],
      check: [
        '"Space Mono"',
        '"SFMono-Regular"',
        '"Roboto Mono"',
        'Menlo',
        'Consolas',
        'monospace',
      ],
      'check-handwriting': ['Damion', 'cursive'],
    },
    fontWeight: {
      normal: 400,
      medium: 500,
      bold: 600,
    },
    borderWidth: {
      DEFAULT: '0.5px',
      0: '0',
      1: '1px',
      2: '2px',
    },
    borderRadius: {
      none: '0',
      DEFAULT: 'var(--radius-md)',
      sm: 'var(--radius-sm)',
      md: 'var(--radius-md)',
      lg: 'var(--radius-lg)',
      xl: 'var(--radius-xl)',
      full: '999px',
    },
    boxShadow: {
      none: 'none',
      DEFAULT: 'var(--shadow-md)',
      border: 'var(--shadow-border)',
      sm: 'var(--shadow-sm)',
      'border-sm': 'var(--shadow-border-sm)',
      md: 'var(--shadow-md)',
      'border-md': 'var(--shadow-border-md)',
      lg: 'var(--shadow-lg)',
      'border-lg': 'var(--shadow-border-lg)',
    },
    extend: {
      backgroundImage: {
        'check-pattern':
          'url(\'data:image/svg+xml,%3Csvg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 56 28" width="56" height="28"%3E%3Cpath fill="%23D3DFEB" fill-opacity="0.75" d="M56 26v2h-7.75c2.3-1.27 4.94-2 7.75-2zm-26 2a2 2 0 1 0-4 0h-4.09A25.98 25.98 0 0 0 0 16v-2c.67 0 1.34.02 2 .07V14a2 2 0 0 0-2-2v-2a4 4 0 0 1 3.98 3.6 28.09 28.09 0 0 1 2.8-3.86A8 8 0 0 0 0 6V4a9.99 9.99 0 0 1 8.17 4.23c.94-.95 1.96-1.83 3.03-2.63A13.98 13.98 0 0 0 0 0h7.75c2 1.1 3.73 2.63 5.1 4.45 1.12-.72 2.3-1.37 3.53-1.93A20.1 20.1 0 0 0 14.28 0h2.7c.45.56.88 1.14 1.29 1.74 1.3-.48 2.63-.87 4-1.15-.11-.2-.23-.4-.36-.59H26v.07a28.4 28.4 0 0 1 4 0V0h4.09l-.37.59c1.38.28 2.72.67 4.01 1.15.4-.6.84-1.18 1.3-1.74h2.69a20.1 20.1 0 0 0-2.1 2.52c1.23.56 2.41 1.2 3.54 1.93A16.08 16.08 0 0 1 48.25 0H56c-4.58 0-8.65 2.2-11.2 5.6 1.07.8 2.09 1.68 3.03 2.63A9.99 9.99 0 0 1 56 4v2a8 8 0 0 0-6.77 3.74c1.03 1.2 1.97 2.5 2.79 3.86A4 4 0 0 1 56 10v2a2 2 0 0 0-2 2.07 28.4 28.4 0 0 1 2-.07v2c-9.2 0-17.3 4.78-21.91 12H30zM7.75 28H0v-2c2.81 0 5.46.73 7.75 2zM56 20v2c-5.6 0-10.65 2.3-14.28 6h-2.7c4.04-4.89 10.15-8 16.98-8zm-39.03 8h-2.69C10.65 24.3 5.6 22 0 22v-2c6.83 0 12.94 3.11 16.97 8zm15.01-.4a28.09 28.09 0 0 1 2.8-3.86 8 8 0 0 0-13.55 0c1.03 1.2 1.97 2.5 2.79 3.86a4 4 0 0 1 7.96 0zm14.29-11.86c1.3-.48 2.63-.87 4-1.15a25.99 25.99 0 0 0-44.55 0c1.38.28 2.72.67 4.01 1.15a21.98 21.98 0 0 1 36.54 0zm-5.43 2.71c1.13-.72 2.3-1.37 3.54-1.93a19.98 19.98 0 0 0-32.76 0c1.23.56 2.41 1.2 3.54 1.93a15.98 15.98 0 0 1 25.68 0zm-4.67 3.78c.94-.95 1.96-1.83 3.03-2.63a13.98 13.98 0 0 0-22.4 0c1.07.8 2.09 1.68 3.03 2.63a9.99 9.99 0 0 1 16.34 0z"%3E%3C/path%3E%3C/svg%3E\')',
        highlight:
          'linear-gradient(to right, rgba(250, 247, 133, 0.66), rgba(250, 247, 133, 0.1))',
      },
      colors: {
        primary: '#ec3750',
        slate: '#3c4858',
        smoke: '#e0e6ed',
        muted: '#8492a6',
        snow: '#f9fafc',
        darkless: '#252429',
        dark: '#17171d',
        darker: '#121217',
        black: '#1f2d3d',
        primary: '#ec3750',
        red: "#ec3750",
        orange: "#ff8c37",
        yellow: "#f1c40f",
        green: "#33d6a6",
        cyan: "#5bc0de",
        blue: "#338eda",
        purple: "#a633d6"
      },
    },
  },
  darkMode: ['selector', '[data-dark="true"]'],
  plugins: [
    plugin(({ addVariant, theme }) => {
      // Where ledger rows get their full set of columns. Popovers are narrower
      // than the window, so rows inside one keep the mobile layout at any
      // window size. Use this instead of `sm:` in ledger tables, so a row and
      // its header always switch together.
      addVariant(
        'ledger-wide',
        `@media (min-width: ${theme('screens.sm')}) { &:not(.modal--popover *) }`
      )
    }),
  ],
}
