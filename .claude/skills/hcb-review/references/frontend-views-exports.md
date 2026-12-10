# Frontend, Views, Turbo, CSS & Exports Invariants

Owning guides: `dev-docs/guides/herb_views.md`, `dev-docs/guides/modals.md`.

## Herb / ReActionView & Helpers
- **Template validation is test-only:** `config/initializers/reactionview.rb` sets `validation_mode = :raise` in test and `:none` elsewhere; `.herb.yml` enables only a small opt-in rule set (not unsafe attribute output). Views with no spec coverage ship unvalidated — read changed `.html.erb` templates closely for syntax/structure and unsafe output.
- **Client state is not server validation:** In reactive views, hidden inputs still submit and enforce `required`; only `hidden` + `disabled` on a `<fieldset>` excludes them. Never trust which form section was visible client-side.
- **Reactive-view constraints (`dev-docs/guides/herb_views.md`):** Do not read reactive state inside helper calls; pass literal hashes to `tag.*`/`content_tag`/`link_to`; use literal defaults when an action sets a literal; reactive state does not reach inside an open `<dialog>` modal. Keep gem and npm `reactionview` versions locked together.
- **Two JS pipelines & helpers:** Sprockets (`application`: jQuery, `jquery_ujs`, `global.js`, `ui.js`) coexists with Webpack (`bundle`: Turbo, Stimulus, React). With `include_all_helpers = false`, new helper modules only reach other controllers' views if included in `ApplicationHelper` or the target controller.
- **Route helpers (`config/routes.rb`):** Verify every `_path`/`_url` call passes all required params (`:id`, `:organization_id`, `:event_id`) and respects shallow nesting.
- **Partials & `.try` predicates:** Prefer local variables over `@ivars` inside reusable partials (avoids `NoMethodError` from Turbo Stream or alternate callers), and verify `.try(:method)` calls include `?` on boolean predicates (e.g., `.try(:locked?)`, not `.try(:locked)`).

## Turbo, Modals & Broadcasts
- **Modals (`dev-docs/guides/modals.md`):** `<dialog>` modals move to the end of `<body>` while open, making them frame-agnostic (links/forms navigate the page, not the frame). Flag `<form>` modals nested inside another `<form>` or depending on surrounding Herb reactive state.
- **Turbo Frames & custom streams:** Frame responses need a matching frame ID or `_top`. New custom Turbo Stream actions require both a Ruby helper and a JS branch in the `turbo:before-stream-render` handler. Keep `popover_history.js` imported before Turbo.
- **Broadcasts have no `current_user` (P0 leak risk):** `broadcasts_refreshes_to` is safe (each viewer re-renders with their own permissions). `broadcast_replace_to` / `broadcast_append_to` renders **once** for all subscribers — any broadcast partial must never branch on `current_user`, viewer role, or private fields.

## Stimulus & Overlays
- **Page-wide listeners:** Ledger pages host hundreds of controller instances. `window`/`document` listeners must attach only while active (or delegate once), always detach in `disconnect()`, avoid hijacking events from sibling forms, and never rebind on `turbo:frame-load` or attach whole-page `MutationObserver`s.
- **Overlays:** Participate in the Escape stack (`addLayer`/`removeLayer`); anything portaled to `<body>` above modals needs `z-index > 2000` and `data-above-modals`.

## CSS, Tailwind & Dark Mode
- **Global stylesheet blast radius:** `application.scss` and component partials style bare HTML elements (`*`, `a`, `h1`–`h4`, `label`, `select`, `input`, `fieldset`) with no stylelint or visual regression in CI. Treat changes to bare-element rules as high blast-radius (can be P1 if they break core forms/layouts).
- **Tailwind constraints:** `preflight: false`; `container`, `border`, and `bg-black` are blocklisted; content globs scan `*.html.erb`, helpers, and JS only — classes inside `.turbo_stream.erb`, `.pdf.erb`, or dynamic string interpolation are **purged**.
- **Dark mode & separate bundles:** `app/assets/stylesheets/_dark.scss` (`html[data-dark='true']`) and Tailwind (`[data-dark="true"]`) override light colors; new colors need dark counterparts. `admin.scss` and `mailer.scss` are separate bundles; PDFs render with `layout: false` (no app CSS).

## XSS, CSP & Client Storage
- **CSP is report-only by default (`config/initializers/secure_headers.rb`):** Do not treat CSP as an active XSS backstop. Inline JS (`on*=` attributes, non-nonced `<script>` tags) is eliminated on `main` — reject any new inline event handler or un-nonced script.
- **Audit every raw output & JS sink:** Inspect every `.html_safe`, `<%==`, `raw`, `erb_lint:disable ErbSafety`, new `config/brakeman.ignore` entry, and JS `innerHTML`/`insertAdjacentHTML` sink (including TipTap nodes). Avoid caching role- or user-sensitive HTML in `localStorage` across user switches on shared browsers.
- **Markdown & custom link schemes:** Custom Markdown link renderers (e.g., Redcarpet `link` callbacks) pass `javascript:`/`data:` URLs straight to `link_to` unless `safe_links_only` or an explicit `http(s):`/`/` scheme check is enforced — always flag when exposed to untrusted or unauthenticated inputs.

## CSV & PDF Exports
- **CSV formula injection (`app/lib/safe_csv.rb`):** `SafeCsv` is **opt-in**. Flag bare `CSV.generate` / `csv <<` outputting user-controlled strings without `SafeCsv.sanitize` (and note `SafeCsv` checks only the first character, so leading whitespace/CR/LF before `= + - @ | \t` still needs care).
- **Export redaction parity (`app/controllers/exports_controller.rb`):** CSV, JSON, and Ledger exports redact independently on `public_only: !organizer_signed_in?` — any new exported field must be gated across all formats. Signed-in GET exports must ignore `params[:email]`.
- **PDFs (`render_pdf`):** Rendered synchronously via external Cloudflare headless Chrome (JS off, remote fetches on). Unescaped output in `.pdf.erb` enables HTML/SSRF injection and document forgery on signed letters, pay stubs, and statements.

## View Role Parity & Fragment Caches
- **View gates must be `>=` action policy:** `admin_tool` renders for read-only auditors (`User#auditor?`), `admin_tool_if(cond)` shows content to **everyone** when `cond` is false, and `organizer_signed_in?(as:)` passes auditors as `:reader` and admins as `:member` (not `:manager`). Gate mutating controls on `policy(...)` or `admin_signed_in?`.
- **Fragment caches (`cache ...`):** Must be role-invariant or include viewer role/permissions and org visibility in the cache key.
