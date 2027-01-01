---
name: HCB
description: Hack Club's open-source fiscal sponsorship app — a friendly, precise ledger for teen-run organizations.
colors:
  hack-club-red: "#ec3750"
  signal-blue: "#338eda"
  mint-green: "#33d6a6"
  mint-green-deep: "#1f8164"
  sky-cyan: "#5bc0de"
  ember-orange: "#ff8c37"
  pending-yellow: "#f1c40f"
  ai-purple: "#a633d6"
  error-oxblood: "#891a2a"
  ink: "#1f2d3d"
  slate: "#3c4858"
  muted: "#8492a6"
  muted-text: "#5f6d82"
  smoke-dark: "#c0ccda"
  smoke: "#e0e6ed"
  snow-dark: "#eff2f7"
  snow: "#f9fafc"
  white: "#ffffff"
  night: "#17171d"
  night-deep: "#121217"
  night-raised: "#252429"
typography:
  headline-xl:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "2rem"
    fontWeight: 700
    lineHeight: 1.125
    letterSpacing: "-0.02em"
  headline:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "1.5rem"
    fontWeight: 600
    lineHeight: 1.125
    letterSpacing: "-0.02em"
  title:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "1.25rem"
    fontWeight: 600
    lineHeight: 1.125
    letterSpacing: "-0.02em"
  body:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "1rem"
    fontWeight: 400
    lineHeight: 1.5
  label:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "0.875rem"
    fontWeight: 500
    lineHeight: 1.25
  eyebrow:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Fira Sans', Oxygen, Ubuntu, 'Helvetica Neue', sans-serif"
    fontSize: "0.875rem"
    fontWeight: 600
    lineHeight: 1.5
  mono:
    fontFamily: "ui-monospace, 'SFMono-Regular', 'Roboto Mono', Menlo, Consolas, monospace"
    fontSize: "0.875rem"
    fontWeight: 400
rounded:
  sm: "4px"
  md: "6px"
  lg: "8px"
  xl: "12px"
  2xl: "18px"
  full: "999px"
spacing:
  "1": "8px"
  "2": "16px"
  "3": "32px"
  "4": "48px"
  "5": "64px"
components:
  button-default:
    backgroundColor: "{colors.white}"
    textColor: "{colors.ink}"
    rounded: "{rounded.md}"
    padding: "0 16px"
    height: "36px"
    typography: "{typography.body}"
  button-default-hover:
    backgroundColor: "#f2f2f2"
  button-info:
    backgroundColor: "#74b2e6"
    textColor: "#164b78"
    rounded: "{rounded.md}"
    padding: "0 16px"
    height: "36px"
  button-info-hover:
    backgroundColor: "#5ea6e2"
    textColor: "#0a2337"
  button-primary:
    backgroundColor: "#f96c7f"
    textColor: "#210307"
    rounded: "{rounded.md}"
    padding: "0 16px"
    height: "36px"
  button-primary-hover:
    backgroundColor: "#f8455d"
  button-success:
    backgroundColor: "{colors.mint-green}"
    textColor: "#0a3327"
    rounded: "{rounded.md}"
    padding: "0 16px"
    height: "36px"
  button-success-hover:
    backgroundColor: "#28c798"
  button-destroy:
    backgroundColor: "{colors.white}"
    textColor: "{colors.error-oxblood}"
    rounded: "{rounded.md}"
    padding: "0 16px"
    height: "36px"
  button-small:
    padding: "4px 16px"
    typography: "{typography.label}"
  icon-button-pop:
    backgroundColor: "rgba(132, 146, 166, 0.125)"
    textColor: "#525f72"
    rounded: "{rounded.xl}"
    size: "36px"
  card:
    backgroundColor: "{colors.white}"
    rounded: "{rounded.lg}"
    padding: "16px"
  card-sunken:
    backgroundColor: "rgba(224, 230, 237, 0.5)"
    rounded: "{rounded.lg}"
    padding: "16px"
  input:
    backgroundColor: "transparent"
    textColor: "{colors.ink}"
    rounded: "{rounded.md}"
    padding: "4px 8px"
    height: "36px"
    width: "24rem"
  badge-count:
    backgroundColor: "{colors.hack-club-red}"
    textColor: "{colors.white}"
    rounded: "{rounded.full}"
    padding: "4px 10px"
  badge-status-success:
    backgroundColor: "rgba(51, 214, 166, 0.125)"
    textColor: "{colors.mint-green-deep}"
    rounded: "{rounded.full}"
    padding: "4px 10px"
  modal:
    backgroundColor: "{colors.white}"
    rounded: "{rounded.2xl}"
    padding: "32px"
    width: "36rem"
  menu:
    backgroundColor: "{colors.white}"
    rounded: "{rounded.xl}"
  sidebar:
    backgroundColor: "rgba(255, 255, 255, 0.8)"
    width: "18rem"
  nav-item-current:
    backgroundColor: "rgba(236, 55, 80, 0.1)"
    textColor: "{colors.hack-club-red}"
    rounded: "{rounded.lg}"
---

# Design System: HCB

## Overview

**Creative North Star: "The Friendly Ledger"**

HCB is a money tool first. A teenager opens it to see a balance, check a transaction, upload a receipt, or send a payment, and every screen has to read as trustworthy and exact. The system gets there through restraint: system fonts, near-white pages, white cards with hairline borders, tabular numbers, and a neutral slate-ink text scale. Nothing is decorative for its own sake, and the interface stays out of the way of the numbers.

The friendliness comes from Hack Club, not from ornament. Hack Club red marks where you are, not what to click. Colored buttons use soft pastel fills with dark text, which reads approachable rather than alarming. Copy is warm and plain. Emoji show up in callouts, and the product keeps a few deliberate easter eggs (seasonal flying ghosts, gold "fancy" and "icy" transaction rows for special transfers). These are rare, earned moments. They never touch a money figure or a form a user is trying to finish.

Interaction is tactile and snappy. Hover states land instantly (`transition-duration: 0s`) and ease back out over 125ms. Borders are half-pixel hairlines. Surfaces sit just barely above the page. Light and dark themes are both first-class: dark is a near-black violet-gray (not pure black, not navy), set via `html[data-dark]` from a cookie or the system preference.

**Key Characteristics:**
- System-font UI with tight, slightly negative-tracked semibold headings and tabular figures everywhere money appears.
- Near-white page (`snow`), white cards, half-pixel inset borders, whisper-soft shadows.
- Hack Club red is the "you are here" signal (current nav item, active tab, count badges, progress bar), not a generic CTA fill.
- Pastel-tinted buttons with deep same-hue text; status shown as 12.5%-alpha tinted pills.
- Instant-on hover, 125ms ease-out; modals scale in from 0.9 and leave faster than they arrive.
- Full parity dark theme on `#17171d` with raised surfaces at `#252429`.
- Playfulness is rare and deliberate.

**Scope.** This document covers the signed-in app and the public pages built on it (organization transparency pages, donation forms, login, card grants, reimbursements). The marketing pages (`app/views/marketing`, `components/_marketing.scss`) are a separate surface: they load Hack Club's **Phantom Sans** from `assets.hackclub.com` and force light mode. Don't bring Phantom Sans into the app, and don't use the app's system stack on marketing. The admin tooling (`admin.scss`, admin layout) is internal and excluded; don't copy its patterns into user-facing UI.

## Colors

A cool, slate-tinted neutral scale carries almost everything. A bright Hack Club palette appears only as meaning: location, status, or intent.

### Primary
- **Hack Club Red** (`hack-club-red`): The brand and the "you are here" color. Used for the current sidebar item (red icon and text on a 10% red wash), the active tab underline (2px), numeric count badges, the Turbo progress bar, the sign-in title on the login page, and the "HCB" link in the transparency banner. As a button it's a lightened coral fill (`#f96c7f`) with near-black red text, never solid red with white text.

### Secondary
- **Signal Blue** (`signal-blue`): Information and focus. Used for every focus ring (`0 0 0 3px` at 25% alpha plus a hairline in full blue), checkbox accent color, text selection background, `bg-info` buttons, and default `input[type=submit]`, which render as a mid-blue fill with deep-navy text. Also the active color of filter tabs.
- **Mint Green** (`mint-green`, deep variant `mint-green-deep`): Success and money coming in. Used for success buttons (for example "Subscribe" on org pages, "Continue" on donation), success pills (12.5% mint wash with deep-green text), and dev-tools outlines.

### Tertiary
- **Ember Orange** (`ember-orange`): Warnings, and the highlight flash when a `:target` card is linked to.
- **Pending Yellow** (`pending-yellow`): Pending state for pills and status dots, and the admin-only wash.
- **Sky Cyan** (`sky-cyan`): Accent, rarely used.
- **AI Purple** (`ai-purple`): Marks AI-assisted features only, sometimes as a subtle top-to-bottom gradient fill.
- **Error Oxblood** (`error-oxblood`): A desaturated deep red for error text, invalid field labels and borders, and destructive button text. It's deliberately distinct from Hack Club Red, so an error never reads as "current location."

### Neutral
- **Ink** (`ink`): Default body text in light mode. A deep blue-slate, not black.
- **Slate** (`slate`): Secondary text, link hover, table-row links, readonly field text.
- **Muted** (`muted`): Tertiary text: table headers, sidebar section labels, inactive tabs, nav icons, `$` prefixes, plain link color. Under 4.5:1 on light backgrounds, so use **Muted Text** (`muted-text`) when muted copy has to be readable body text.
- **Smoke Dark / Smoke** (`smoke-dark`, `smoke`): Dividers (`hr`), sunken card fill (smoke at 50%), body text in dark mode (smoke).
- **Snow Dark** (`snow-dark`): Menu hover and selection background.
- **Snow** (`snow`): The light-mode page background (`--bg-color`) and `theme-color`.
- **White** (`white`): Cards, menus, modals, and default buttons in light mode.
- **Night** (`night`): Dark-mode page background and `theme-color`.
- **Night Deep** (`night-deep`): Deepest dark surface; hovered table rows in dark mode.
- **Night Raised** (`night-raised`): Dark-mode cards, menus, modals, and default buttons.

Hairline borders are a translucent neutral, not a token: `rgba(200, 200, 200, 0.3)` at 0.5px on most edges (cards, tables, sidebar, h1 underline), `rgba(255, 255, 255, 0.125)` in dark mode.

### Named Rules
**The You-Are-Here Rule.** Hack Club Red marks location and attention (current page, active tab, unread count), not general actions. A screen's primary action uses a tinted button (info, success, or default), not a red slab.

**The Tinted Status Rule.** Status is a 12.5%-alpha wash of the status color with the color (or its deep variant) as text, in a full pill. Never a saturated fill with white text, except the red count badge.

**The Two Reds Rule.** Brand red and error red are different colors with different jobs. Errors use Error Oxblood (or the callout's `#d73a49`), never `hack-club-red`.

## Typography

**Display Font:** none. The app uses the OS system UI font throughout.
**Body Font:** `system-ui` stack (SF Pro on Apple, Segoe UI on Windows, Roboto on Android).
**Label/Mono Font:** `ui-monospace` stack (SF Mono, Roboto Mono, Menlo, Consolas) for code, account and routing numbers, and card numbers on the virtual card art.

**Character:** Native, fast, and unpretentious. The system font makes HCB feel like a tool that belongs on the device, and lets the numbers and the organization's own name carry the page. Hierarchy comes from weight and tight negative tracking on headings, not from a display face.

### Hierarchy
- **Headline XL** (700, 2rem, 1.125, -0.02em): Page titles (`h1`), for example "Home" or "Transactions". Each sits on a 0.5px hairline underline with 0.5rem bottom padding.
- **Headline** (600, 1.5rem, 1.125, -0.02em): Section titles and card titles (`h2`), for example "Recent activity" or "Team members".
- **Title** (600, 1.25rem): `h3` subsections. `h4` is 1.125rem.
- **Body** (400, 16px, 1.5): Everything else. `strong` is 600, never 700.
- **Label** (500, 0.875rem): Table headers (in Muted), filter tabs, small buttons, and badges (0.75rem).
- **Eyebrow** (600, 0.875rem, uppercase, 80% opacity): Labels above values, for example "TOTAL REVENUE" above an amount, or "DONATE TO" above an org name (letter-spaced on that page). Sidebar section headers ("RECEIVE", "SPEND") are a 12px/700 uppercase muted variant.
- **Money figures (`.stat__value`):** 2rem/600, line-height 1, nowrap, with the `$` unit added by CSS and a 75%-opacity label (`.stat__label`) above it. The dashboard's "Account balance" figure renders larger. All money renders with `font-variant-numeric: tabular-nums` and cents (`render_money`).

Only three weights exist (Tailwind `fontWeight`): 400, 500, 600. Tailwind's `font-bold` is 600. The `h1` page title at 700 is the one exception.

### Named Rules
**The Tabular Money Rule.** Every table cell and every amount uses tabular numerals so columns of money align. Never set money in a proportional or display face.

**The One Family Rule.** The app uses the system stack only. Phantom Sans belongs to marketing; Space Mono and Damion appear only inside the check-deposit artwork.

## Layout

- **App shell:** a fixed 18rem (`w-72`) left sidebar at 1024px and above, translucent white (`rgba(255,255,255,0.8)`) with `backdrop-blur-xl`. Below 1024px it slides in from the left over a 20% black overlay (0.3s), triggered by a hamburger `pop` button. The sidebar holds the org switcher (logo / org name), the command bar trigger (⌘K), nav grouped under uppercase section labels with hairline rules, and the user menu pinned at the bottom.
- **Content width:** `.container` is 64rem max, centered, with variants `--xl` 72rem, `--sm` 56rem, `--xs` 28rem (auth and small forms), and `--full`. Narrow forms (donation) sit in roughly a 24rem column. Inputs cap at `max-width: 24rem` by default; number and money inputs at 15–16rem.
- **Grids:** `.grid` uses a 1rem gap. Dashboard cards are a two-column grid at desktop that collapses to one column on phones. `.mixed-grid` is `repeat(auto-fill, minmax(20rem, 1fr))`.
- **Page header (`.heading`):** flex row of title plus actions, with `gap: 1rem` and wrapping. The first button is pushed right with `margin-left: auto`. In `h2/h3` headings, buttons drop to `btn-small`.
- **Spacing rhythm:** Basscss-style scale of 8 / 16 / 32 / 48 / 64px (`m1`–`m5`, `p1`–`p5`) alongside Tailwind utilities. Cards pad 16px; modals pad 32px (16px horizontal on phones). Fields stack with 1rem bottom margin.
- **Breakpoints in use:** 32em (512px: phone vs larger; table padding, button groups, modal width), 48em (768px: popover sheet vs side panel), 56em, 1024px (sidebar pinned), 72em (table max width).
- **Tables:** full width, `border-collapse`, 0.5px row hairlines, cells `0.5rem` padded with 1rem on the first column, `white-space: nowrap`. Wide tables scroll inside `.table-container` (8px radius, hairline border).
- **Print:** chrome (dock, buttons, filters, pagination) is hidden; everything prints black on white.

## Elevation & Depth

Hybrid, and very shallow. Depth comes mostly from tone (white cards on a snow page; `#252429` cards on `#17171d` in dark) plus a half-pixel inset "shadow border." Real drop shadows are reserved for floating layers. Shadows are low-alpha, layered, and never colored, except the warning and info card glows.

### Shadow Vocabulary
- **Shadow border** (`box-shadow: inset 0 0 0 0.5px rgba(0,0,0,0.125)`): The hairline edge on buttons and cards. In dark mode it becomes `rgba(255,255,255,0.25)`.
- **sm** (`0 2px 2px rgba(0,0,0,0.04)`): Resting cards (paired with the shadow border as `--shadow-border-sm`) and hovered table rows.
- **md** (`0 2px 2px rgba(0,0,0,0.04), 0 8px 8px -8px rgba(0,0,0,0.04)`): Default Tailwind `shadow`; hovered default buttons.
- **lg** (`0 2px 2px rgba(0,0,0,0.04), 0 8px 16px -4px rgba(0,0,0,0.04)`): Sidebar.
- **Menu** (`--shadow-menu`): Dropdowns and popovers. Border, a 1px contact shadow, and a 16–24px soft spread at 6%.
- **Modal** (`--shadow-modal`): Dialogs. The same recipe at a 24–32px spread.
- **Physical card** (`0 4px 6px -1px rgb(0 0 0 / 0.1)` rising to a 20–25px spread on hover): The card-art component only, which also tilts in 3D.

Backdrops are `rgba(0,0,0,0.3)` (light) or `0.5` (dark), shared by modals, menus, and alerts.

### Named Rules
**The Barely-There Rule.** Resting surfaces lift by at most `--shadow-border-sm`. If you can clearly see a card's shadow at rest, it's too heavy.

**The Float-Only Rule.** Menu and modal shadows are for things that float above the page. Never put them on inline cards.

## Shapes

Gently rounded, never pill-shaped except for badges and avatars. Radii scale with the size of the thing: small inline elements 4px, controls 6px, cards and rows 8px, menus and pop buttons 12px, modals 18px (and an 18px top-only sheet on phones). Badges, avatars, count bubbles, and the switch track are fully round.

Borders are half-pixel hairlines (Tailwind's default `border` is 0.5px). Heavier strokes are intentional signals: the 2px active-tab underline, the 1.5px invalid-upload ring, dashed outlines for file drop zones and dev tools, and the dotted orange outline for admin-only controls.

Two signature silhouettes: the **HCB logo tile** (a rounded-square app icon with the bank-columns glyph; `logo-{production,staging,development}[-dark]` variants are color-coded by environment, so green in development is not the brand color, plus seasonal and birthday swaps via `by_season` and `logo-party`) and the **payment card art** (364:224 aspect ratio, 12px radius, mono numbers, 3D tilt on hover, a diagonal clip-path split when canceled).

## Components

### Buttons
Tactile and snappy: compact, hairline-edged, colored by intent with soft fills and deep same-hue text.
- **Shape:** gently rounded (6px), fixed 36px height, 0 16px padding, 16px/600 label. Leading icons are 24px with a -4px/6px margin nudge.
- **Default:** white with the shadow border and ink text. Hover goes instantly to `#f2f2f2` with a md shadow. Dark mode uses `night-raised`, hovering lighter.
- **Info / submit (`bg-info`, `input[type=submit]`):** mid-blue fill, deep-navy text. The most common "primary" form action.
- **Success (`bg-success`):** mint fill, deep-green text. Used for positive and money-in actions.
- **Primary (`bg-primary`):** coral fill, near-black red text. Use sparingly (see The You-Are-Here Rule).
- **Destroy (`bg-error`, `btn--destroy`):** white button with oxblood text that washes 12.5% red on hover. Destructive actions never get a solid red fill.
- **Others:** `bg-muted`, `bg-smoke`, `bg-slate`, `bg-warning`, `bg-purple`/`bg-ai` follow the same tinted-fill, deep-text recipe. `btn-text` is transparent.
- **Small (`btn-small`):** 0.875rem/600, 4px 16px padding, auto-applied inside h2/h3 headings.
- **Focus:** `focus-visible` shows an info hairline plus a 3px 25%-alpha blue ring.
- **Disabled:** 50% opacity, no pointer events.
- **Groups (`.btn-group`):** joined with shared outer radii at 512px and up; wrap with 8px gaps on phones.
- **Motion:** hover snaps (0s), release and blur ease over 125ms.

### Icon buttons ("pop")
36px square, 12px radius, muted at a 12.5% wash with a darker muted glyph. Hover goes to 20%, active to 25%. Status variants (`success`, `pending`, `muted`) tint the wash. Used for the hamburger, close, overflow menus, and editor toolbar buttons. Icons come from **`@hackclub/icons`**, rendered inline via the `inline_icon` helper and filled with `currentColor`.

### Badges and pills
- **Count badge:** solid Hack Club Red full pill, white 0.75rem/500 tabular text, 4px 10px padding.
- **Status pill:** 12.5% wash plus color text (success uses `mint-green-deep`, muted uses slate).
- **List badge:** small outlined muted pill, for example "BETA" next to a nav item.
- **Tag (`tx-tag`):** transparent with a 0.5px hairline, slate text, truncated at 20rem. Org tags carry an emoji and a color from the eight-color tag palette.
- **Status dot:** small rounded square before a row label.

### Cards / Containers
- **Corner style:** 8px.
- **Background:** white, or `night-raised` in dark.
- **Shadow strategy:** `--shadow-border-sm` at rest (The Barely-There Rule). `card--sunken` is flat smoke at 50%. `b--warning` and `b--info` add a faint colored glow.
- **Internal padding:** 16px. `card__banner` bleeds edge to edge with -1rem margins for header and footer strips.
- **Interactive (`card--hover`):** brightness 0.94 on hover (1.05 in dark), with no movement.
- **Ledger item / HCB code:** card with a hairline border, a details strip on a 75% light-gray band, uppercase eyebrow labels, and an italic centered footer.
- **Callouts:** 8px radius, 1px colored border, pale tinted background, colored text, optional leading emoji, in info, warning, error, and success variants with dark-mode backgrounds (`#051225`, `#31260c`, `#170708`, `#07170c`).

### Inputs / Fields
- **Style:** transparent background, 1px hairline (`gray-200`, `gray-700` in dark), 6px radius, 36px minimum height, 4px 8px padding, 16px text, full width up to 24rem. Placeholder uses smoke-dark (muted in dark).
- **Focus:** border goes Signal Blue plus a 3px 25%-alpha blue ring, the same as buttons.
- **Labels:** sit above the field. Help text in muted sits between the label and the field.
- **Money field:** a muted `$` prefix glyph, 15rem max.
- **Error:** label in oxblood/500 and border in oxblood (`.field_with_errors`).
- **Disabled/readonly:** slate text, `no-drop` cursor.
- **Checkbox:** native, with `accent-color` Signal Blue. Toggle switches are 60×34 pill tracks.
- **File upload:** dashed info-blue label button, or a dashed drop zone. Invalid uploads get a 1.5px red ring on a 10% red wash.

### Navigation
- **Sidebar (dock):** 14px items with 28px muted-filled icons, 8px radius, 2px gap. Hover is a 5% black wash that snaps on. Current item is red text, red icon, and a 10% red wash. Sections are introduced by 12px/700 uppercase muted labels and separated by hairlines. Collapsible groups use `<details>` with a rotating chevron.
- **Tabs (`.tab-container`):** muted 500-weight labels with a 1.25rem gap over a 0.5px smoke baseline. The active tab is red with a 2px red underline. They scroll horizontally on overflow.
- **Filter tabs:** compact 24px chips at 60% opacity. Active is blue at full opacity, or a red-underlined "bordered" variant.
- **Command bar:** ⌘K, shown in the sidebar as a soft gray field with key caps.
- **Mobile:** the sidebar becomes an off-canvas drawer, and popover modals become bottom sheets (80vh, 18px top radius).

### Modals and menus
- **Modal:** native `<dialog>`, white or `night-raised`, 18px radius, 32px padding, 36rem wide (48–52rem `--wide`, 70rem `--huge`), `--shadow-modal`. Enters by scaling from 0.9 with a fade over 0.2s and exits faster (0.15s). `modal--popover` is a right-side panel (`calc(100dvh - 24px)`, 12px inset) that slides 10% on desktop and becomes a bottom sheet on phones.
- **Menu:** 14rem minimum, 12px radius, `--shadow-menu`, 0.875rem items, `snow-dark` hover. Anchored with a small arrow caret that animates in over 0.15s.

### Signature: Payment card art
The virtual and physical HCB card renders as a 364:224 card at up to 20rem, with 12px radius, mono 1.25rem white numbers, a cover background image, and a soft shadow that deepens on hover with a slight 3D tilt. Deactivated cards are fully grayscale. Canceled cards split diagonally into two clipped halves. This is the one place in the app that uses shadow-heavy depth and texture.

## Do's and Don'ts

### Do:
- **Do** build with the existing classes and helpers (`.btn` plus a `bg-*` intent, `.card`, `.pop`, `.badge`, `.heading`, `.callout`, `inline_icon`, `render_money`) before writing new CSS. Tailwind utilities are available (preflight off, dark variant on `[data-dark="true"]`).
- **Do** design every surface in both themes. Light uses snow (`#f9fafc`), white cards, and ink text; dark uses night (`#17171d`), night-raised cards, and smoke text. Use `[data-dark='true']` overrides or Tailwind `dark:`.
- **Do** use 0.5px hairlines and `--shadow-border-sm` for card edges, and keep resting shadows barely visible.
- **Do** render every amount with `render_money` and tabular numerals, right-aligned in tables.
- **Do** use Hack Club Red for location (current nav, active tab, counts) and the tinted info or success button for a screen's main action.
- **Do** show status as a 12.5% tinted pill with colored text.
- **Do** make hover snap instantly (`transition-duration: 0s`) and release over 125ms ease-in-out. Modals enter at 0.2s and leave at 0.15s. Wrap larger motion in `prefers-reduced-motion`.
- **Do** use the shared focus treatment: Signal Blue hairline plus a 3px 25% blue ring.
- **Do** keep playful touches (emoji in callouts, seasonal effects, celebratory rows) rare and deliberate, limited to celebratory moments and empty states.
- **Do** use `muted-text` (`#5f6d82`), not `muted`, for readable secondary copy on light backgrounds.

### Don't:
- **Don't** make the UI childish or kiddie: no cartoonish illustration, bubbly oversized rounding, rainbow fills, or copy that talks down to teens. They are operating real money.
- **Don't** reach for generic SaaS template patterns: purple-gradient heroes, icon-grid feature cards, glassy gradient stat tiles, or big number-plus-label "metric" boilerplate.
- **Don't** fill primary buttons with solid `#ec3750` and white text, and don't use brand red for errors. Errors use oxblood (`#891a2a`) or the error callout.
- **Don't** add decoration, color, or motion to money figures, balances, or any form someone is in the middle of completing.
- **Don't** introduce new fonts in the app. No Phantom Sans (marketing only), and no web display faces.
- **Don't** use weights above 600 except for the `h1` page title.
- **Don't** use heavy or colored drop shadows on inline cards. Menu and modal shadows are for floating layers only.
- **Don't** copy admin-tool styling (dotted orange `admin-tools` outline, admin layout) into user-facing UI.
- **Don't** use pure black (`#000`) backgrounds in dark mode or pure black text in light mode. Use night (`#17171d`) and ink (`#1f2d3d`).
