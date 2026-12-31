# Frontend, Views, Turbo, CSS & Exports Invariants

Owning guides: `dev-docs/code_style.md`, `dev-docs/guides/herb_views.md`, `dev-docs/guides/modals.md`.

## Partials & Code Style (`dev-docs/code_style.md`)
- **Strict locals:** Partials declare `<%# locals: (...) %>`; optional locals get a `nil` (or literal) default. Adding, renaming or removing a required local raises at render time for every caller that does not pass it, so grep every `render` of a changed partial (including Turbo Stream, mailer and jbuilder callers). A missing required local on a reachable path is `P1`. New partials without strict locals, or using `local_assigns`/instance variables instead, are `P3`.
- **Full-path render calls:** `render "events/nav"` and `render "stripe_cards/stripe_card", stripe_card: @stripe_card`, not `render "nav"` or `render @record` / collection shorthand (Herb lint only catches the short-string form).
- When a template has a **`+sidebar` variant**, trace which version each role renders. Check both versions for changes to shared actions, permission checks and privacy masks.
- **Small conventions (`P3`, mention at most once):** prefer `.presence` over `present? ? x : nil`; sentence case in UI copy; an empty `<th>` gets a comment saying what the column is for.

## Herb / ReActionView & Helpers
- **Render-time validation is test-only:** CI's Herb lint parses every view (`parser-no-errors`), so broken tag structure is caught, but `.herb.yml` enables only an opt-in rule set and `config/initializers/reactionview.rb` validates at render time (`:raise`) only in test. Views with no spec coverage get no render-time check, so read changed `.html.erb` templates closely for semantic problems and unsafe output.
- **Client state is not server validation:** In reactive views, hidden sections still submit their inputs and still enforce `required`; only `disabled` (e.g. on a `<fieldset>`) excludes them. Never trust which form section was visible client-side.
- **Reactive-view constraints (`dev-docs/guides/herb_views.md`):** Do not read reactive state inside helper calls; pass literal hashes to `tag.*`/`content_tag`/`link_to`; use literal defaults when an action sets a literal; reactive state does not reach inside an open `<dialog>` modal. Keep gem and npm `reactionview` versions locked together.
- **Two JS pipelines & helpers:** Sprockets (`app/assets/javascripts/`: jQuery, `jquery_ujs`, `global.js`, `ui.js`) coexists with Webpack (`app/javascript/`: Turbo, Stimulus, React). ESLint and Prettier cover only `app/javascript/`, so read Sprockets JS changes manually. With `include_all_helpers = false`, new helper modules only reach other controllers' views if included in `ApplicationHelper` or the target controller.
- **Route helpers (`config/routes.rb`):** Verify every `_path`/`_url` call passes all required params (`:id`, `:organization_id`, `:event_id`) and respects shallow nesting.
- **Partials & `.try` predicates:** Prefer locals over `@ivars` inside reusable partials (avoids `NoMethodError` from Turbo Stream or alternate callers), and verify `.try(:method)` calls include `?` on boolean predicates (e.g., `.try(:locked?)`, not `.try(:locked)`).

## Turbo, Modals & Broadcasts
- **Modals (`dev-docs/guides/modals.md`):** `<dialog>` modals move to the end of `<body>` while open, making them frame-agnostic (links/forms navigate the page, not the frame). Flag `<form>` modals nested inside another `<form>` or depending on surrounding Herb reactive state.
- **Turbo Frames & custom streams:** Frame responses need a matching frame ID or `_top`. Custom Turbo Stream actions are implemented either in the `turbo:before-stream-render` handler (`app/assets/javascripts/ui.js`) or as `Turbo.StreamActions.*` (e.g. `open_modal` in `app/javascript/modal.js`); a new action needs its Ruby helper and one of those JS implementations. Keep `popover_history.js` imported before Turbo.
- **Broadcasts have no `current_user` (P0 leak risk):** `broadcasts_refreshes_to` is safe (each viewer re-renders with their own permissions). `broadcast_replace_to` / `broadcast_append_to` renders **once** for all subscribers, so a broadcast partial must never branch on `current_user`, viewer role, or private fields.

## Stimulus & Overlays
- **Page-wide listeners:** Ledger pages host hundreds of controller instances. `window`/`document` listeners must attach only while active (or delegate once), always detach in `disconnect()`, avoid hijacking events from sibling forms, and never rebind on `turbo:frame-load` or attach whole-page `MutationObserver`s.
- **Shared controllers:** When a Stimulus controller or view helper used by several views changes behavior (which targets it shows, selects or toggles), grep every `data-controller` / helper consumer and check the new behavior against each one's markup, including duplicated ids and nested instances.
- **Overlays:** Participate in the Escape stack (`addLayer`/`removeLayer`); anything portaled to `<body>` above modals needs `z-index > 2000` and `data-above-modals`.

## CSS, Tailwind & Dark Mode
- For **new wrappers** (including Turbo Frames), compare the rendered DOM before and after, including roles that never see the new control. Read the existing styles on the parent and child. With a long value on a narrow screen, trace which element is the flex or grid item, which can shrink and which clips text. An inline span can still match a truncation selector after it loses the flex sizing that made ellipsis work.
- For **interactive rows**, follow the actual link or click handler to the detail page in each changed branch. A clickable class or pointer cursor alone provides no navigation.
- For **HTML rewrites**, follow a real page through production middleware. Check transformed attributes, embedded expressions and whitespace against the controls and content that depend on them.
- **Global stylesheet blast radius:** `application.scss` and component partials style bare HTML elements (`*`, `a`, `h1`–`h4`, `label`, `select`, `input`, `fieldset`) with no visual regression testing in CI. Treat changes to bare-element rules as high blast-radius (`P1` only when they break a named core flow).
- **Tailwind constraints:** `preflight: false`; `container`, `border`, and `bg-black` are blocklisted; content globs scan `*.html.erb` views, helpers, `.js` files and plain `.css` stylesheets only (read `tailwind.config.*` for the exact list), so classes that appear only inside `.scss`, `.turbo_stream.erb`, `.pdf.erb`, `.text.erb`, or dynamic string interpolation are **purged**.
- **Dark mode & separate bundles:** `app/assets/stylesheets/_dark.scss` (`html[data-dark='true']`) and Tailwind (`[data-dark="true"]`) override light colors; new colors need dark counterparts. `admin.scss` and `mailer.scss` are separate bundles; PDFs render with `layout: false` (no app CSS).

## XSS, CSP & Client Storage
- **CSP is not an XSS backstop (`config/initializers/secure_headers.rb`):** Review output escaping as if no CSP existed. Reject any new inline event handler (`on*=`) or un-nonced `<script>`.
- **Audit every raw output & JS sink:** Inspect every `.html_safe`, `<%==`, `raw`, `erb_lint:disable ErbSafety`, new `config/brakeman.ignore` entry, and JS `innerHTML`/`insertAdjacentHTML` sink (including TipTap nodes). Avoid caching role- or user-sensitive HTML in `localStorage` across user switches on shared browsers.
- **Markdown (`app/services/markdown_service.rb`, `app/services/markdown_scrubber.rb`):** Rendered Markdown goes through `MarkdownScrubber`. Flag new Markdown or rich-text rendering that bypasses the scrubber, and any widening of its allowed tags, attributes or URL protocols.

## Analytics & Session Replay
- When analytics or **session replay** reaches a new page or audience, trace who gets recorded through `ApplicationController#posthog_tracking_active?`, including opt-outs, impersonation and `@force_posthog`. Check what personal or financial data the page renders and what reaches the provider. Confirmed disclosure of private data is `P0`.
- Verify **autocapture and replay separately** in `app/javascript/posthog.js`. Replay masks inputs, `ph-mask` masks text and `ph-no-capture` blocks a subtree. Check titles, URLs, attributes, click properties and network requests against their own sanitizers before claiming a leak or assuming they are safe.

## CSV & PDF Exports
- **CSV formula injection (`app/lib/safe_csv.rb`):** Sanitization is opt-in. Flag new or changed CSV output of user-controlled strings that does not go through `SafeCsv`. Changes to `SafeCsv` itself need specs for every formula-trigger case it is meant to block.
- **Export redaction parity (`app/controllers/exports_controller.rb`, `app/models/export/**`, `app/services/**/export/**`):** CSV, JSON, and Ledger exports redact independently on `public_only: !organizer_signed_in?`; any new exported field must be gated across all formats. Signed-in GET exports must ignore `params[:email]`.
- **PDFs (`render_pdf`):** Rendered synchronously via an external headless Chrome. Unescaped output in `.pdf.erb` enables HTML injection and document forgery on signed letters, pay stubs, and statements.

## View Role Parity & Fragment Caches
- **View gates must be `>=` action policy:** `admin_tool` renders for read-only auditors (`User#auditor?`), `admin_tool_if(cond)` shows content to **everyone** when `cond` is false, and `organizer_signed_in?(as:)` passes auditors as `:reader` and admins as `:member` (not `:manager`). Gate mutating controls on `allowed_to?(...)` or `admin_signed_in?`.
- **Fragment caches (`cache ...`):** Must be role-invariant or include viewer role/permissions and org visibility in the cache key.
