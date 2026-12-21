// Stripe renders in its own frame, so it can't use the app's stylesheet: this
// restates the shared focus ring (--focus-ring-* in _variables.scss).
const focusRing = '2px solid #338eda'

export default {
  card: {
    dark: {
      theme: 'none',
      variables: {
        colorBackground: '#17171d',
        colorText: '#e0e6ed',
        borderRadius: '6px',
        colorDanger: '#ec3750',
      },
      rules: {
        '.Input': {
          border: '1px solid transparent',
        },
        '.Input:focus': {
          outline: focusRing,
          outlineOffset: '-2px',
          boxShadow: 'none',
        },
        // Panels like Link's "save my information" are filled with
        // colorBackground by default, the same as the inputs inside them.
        '.Block': {
          backgroundColor: 'transparent',
          boxShadow: 'none',
          border: '1px solid #17171d',
        },
        '.Tab': {
          border: '2px solid transparent',
        },
        '.Tab--selected': {
          borderColor: '#338eda',
        },
        '.Tab:focus': {
          outline: focusRing,
          outlineOffset: '2px',
          boxShadow: 'none',
        },
      },
    },
    light: {
      theme: 'none',
      variables: {
        colorBackground: '#e0e6ed',
        colorText: '#1f2d3d',
        borderRadius: '6px',
        colorDanger: '#ec3750',
      },
      rules: {
        '.Input': {
          border: '1px solid transparent',
        },
        '.Input:focus': {
          outline: focusRing,
          outlineOffset: '-2px',
          boxShadow: 'none',
        },
        // Panels like Link's "save my information" are filled with
        // colorBackground by default, the same as the inputs inside them.
        '.Block': {
          backgroundColor: 'transparent',
          boxShadow: 'none',
          border: '1px solid #e0e6ed',
        },
        '.Tab': {
          border: '2px solid transparent',
        },
        '.Tab--selected': {
          borderColor: '#338eda',
        },
        '.Tab:focus': {
          outline: focusRing,
          outlineOffset: '2px',
          boxShadow: 'none',
        },
      },
    },
  },
  default: {
    dark: {
      theme: 'none',
      variables: {
        colorBackground: '#252429',
        colorText: '#e0e6ed',
        borderRadius: '6px',
        colorDanger: '#ec3750',
      },
      rules: {
        '.Input': {
          border: '1px solid transparent',
        },
        '.Input:focus': {
          outline: focusRing,
          outlineOffset: '-2px',
          boxShadow: 'none',
        },
        // Panels like Link's "save my information" are filled with
        // colorBackground by default, the same as the inputs inside them.
        '.Block': {
          backgroundColor: 'transparent',
          boxShadow: 'none',
          border: '1px solid #17171d',
        },
        '.Tab': {
          border: '2px solid transparent',
        },
        '.Tab--selected': {
          borderColor: '#338eda',
        },
        '.Tab:focus': {
          outline: focusRing,
          outlineOffset: '2px',
          boxShadow: 'none',
        },
      },
    },
    light: {
      theme: 'none',
      variables: {
        colorBackground: '#ffffff',
        colorText: '#1f2d3d',
        borderRadius: '6px',
        colorDanger: '#ec3750',
      },
      rules: {
        '.Input': {
          border: '1px solid #e0e6ed',
        },
        '.Input:focus': {
          outline: focusRing,
          outlineOffset: '-2px',
          boxShadow: 'none',
        },
        // Panels like Link's "save my information" are filled with
        // colorBackground by default, the same as the inputs inside them.
        '.Block': {
          backgroundColor: 'transparent',
          boxShadow: 'none',
          border: '1px solid #e0e6ed',
        },
        '.Tab': {
          border: '2px solid transparent',
        },
        '.Tab--selected': {
          borderColor: '#338eda',
        },
        '.Tab:focus': {
          outline: focusRing,
          outlineOffset: '2px',
          boxShadow: 'none',
        },
      },
    },
  },
}
