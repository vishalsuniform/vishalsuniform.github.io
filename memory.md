# Project memory

## Product intent & audience

- School uniform e-commerce site; audience is parents ordering uniforms for their children.
- Multi-school support: parent selects a school, then sees only that school's uniform products.
- Owner dashboard planned: hide/remove schools, edit school names/accent colors, edit products (name, description, photo URL), edit per-size prices, add/remove sizes, add products. Changes apply live without republishing.
- Owner account claim flow: visit published site with `#owner` hash, create account with owner email, one-time "Set up owner account" step; only first claimant becomes permanent owner. Claim is one-time only in the real published database — should not be used on throwaway test deploys.
- Exchange/return flow runs through the school desk.
- User's live site is `vishalsuniform.github.io` (currently an old single static HTML file). User wants **one site only**: the new app must replace the old one at the same GitHub Pages address — no second Bolt-published site.
- WhatsApp routing confirmed: general questions go via the floating WhatsApp button; orders at checkout go to the newer number.

## Brand personality & voice

- Professional and trustworthy, production-facing e-commerce.
- Clear, parent-friendly language; guides users through school selection, sizing, and ordering.
- Owner-facing guidance should be step-by-step, plain-language, click-by-click, non-technical (user is not a developer).

## Visual design & UX direction

- Full-featured, production-quality webpages — not cookie-cutter.
- Key surfaces: hero with CTA, nav with store link, school picker, per-school product catalog, size guide, cart, checkout preview, delivery options, owner dashboard (`#owner` route) with sign-in/claim screen.
- Product cards show photo, name, description, sizes with editable prices; schools have visibility toggle (hide vs. permanent remove) and accent color.
- Uses Tailwind CSS classes, Lucide React icons, React hooks; `@/` path alias imports (see `.bolt/prompt` for global instructions).
- All primary navigation wired to the store; floating WhatsApp button for queries, checkout button for orders (two distinct numbers).

## Decisions, constraints & rationale

- Framework: Vite + React (JSX); no extra UI/icon packages beyond Lucide React.
- Checkout intentionally preview-only until account/payment backend exists; orders currently go through WhatsApp.
- School-specific filtering so parents see only relevant uniforms.
- Backend uses Supabase; keys supplied as environment variables (`VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`). Secret values must never be committed or written into memory.
- Deployment: GitHub Actions on the same repo (`vishalsuniform.github.io`), replacing the old static file. `.github/workflows/deploy.yml` added.
  - User's required manual steps (explained click-by-click): add the two Supabase repo secrets, switch Pages source to "GitHub Actions", upload project files (skip `node_modules`, `dist`, and `.env`).
  - Clarified for user: no `.env` file is uploaded or typed manually — the GitHub repo secrets fully replace it; committing `.env` publicly would expose keys.
- SEO: same addresses preserved, so existing ranking carries over.
- Product photos managed via image URLs (user uploads to GitHub image folder, pastes links).
- Build verified passing after navigation wiring and store integration.

## Open questions & assumptions

- Has the user completed the GitHub repo setup (secrets, Pages source switch, file upload) and is the new site live?
- After going live: user should claim owner account once at `vishalsuniform.github.io/#owner` and replace sample prices/photos.
- Payment provider and parent account system not chosen/integrated.
- Product/school data source for real catalog unknown; dashboard implies Supabase database replacing static/mock data.
- Real fulfillment/shipping logic undefined.
- Assume future backend replaces preview checkout without major frontend restructuring.