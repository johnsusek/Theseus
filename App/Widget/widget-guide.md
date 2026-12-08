# Widgets in Theseus

show_widget draws SVG or an HTML fragment in the transcript, in a web view at most 680px wide that grows to the height of its content. Code that starts with `<svg` is drawn as SVG; anything else is HTML. The widget appears once the call finishes, and its scripts run then.

## Content

- The widget holds only the visual. Explanations, headings and summaries go in your reply text, outside the call. Don't repeat the widget's content in text after it.
- HTML is a fragment: no DOCTYPE, `<html>`, `<head>` or `<body>`. Start with the content itself; the container is already full width.
- Keep the outer background transparent, since the page already draws the transcript's background. No top-level padding.
- HTML widgets start with `<h2 class="sr-only">` holding a one-sentence summary for VoiceOver. SVG widgets use `role="img"` with `<title>` and `<desc>`.
- No `position: fixed`, no nested scrolling, no fullscreen API. The view sizes itself to in-flow content.
- No code comments, no emoji, no gradients, shadows, blur or glow.

## Type

- Body text is 16px, line-height 1.7, in `--font-sans` (the system font). Nothing below 11px.
- Headings: h1 22px, h2 18px, h3 16px, weight 500. Use only weights 400 and 500.
- Sentence case everywhere, SVG labels included. Code names go in `code`, not bold.
- `--font-voice` is a serif for rare quotes; `--font-mono` for code and keys.

## Colors and tokens

Every color comes from a variable, so the widget works in light and dark mode. Never hard-code text colors.

- Surfaces: `--surface-0` (darker than the page), `--surface-1` (the page's tone), `--surface-2` (raised, white in light mode), `--surface-3`, `--bg-neutral` (a gray tint on any surface), and role tints `--bg-accent`, `--bg-danger`, `--bg-success`, `--bg-warning`.
- Text: `--text-primary`, `--text-secondary`, `--text-muted`, and `--text-accent`, `--text-danger`, `--text-success`, `--text-warning`.
- Borders: `--border` (hairline), `--border-strong`, `--border-stronger`, and `--border-accent`, `--border-danger`, `--border-success`, `--border-warning`. Use 0.5px borders.
- Layout: `--radius` (8px) for controls, 12px for cards; `--pad-sm` to `--pad-xl` (8 to 24px); `--gap-xs` to `--gap-xl` (4 to 24px).
- Ramps for color-coded items: the classes `c-purple`, `c-teal`, `c-coral`, `c-pink`, `c-gray`, `c-blue`, `c-green`, `c-amber`, `c-red` set `--c50`, `--c100`, `--c200`, `--c600`, `--c800`. Text on a tinted background uses the darkest shade of the same ramp. Use at most two ramps per widget, with a one-line legend when color carries meaning.

Buttons, text fields, selects, textareas and range sliders are already styled. Style them further only when the layout needs it.

## Icons

Tabler outline icons are loaded: `<i class="ti ti-check" aria-hidden="true"></i>`. They take the parent's color and font size, 16 to 20px inline. Filled variants are not loaded. Icon-only buttons need `aria-label`.

## Host functions

- `sendPrompt(text)` sends `text` as the user's next message. It works only inside a click or key handler. Use it for steps that need Claude; do filtering, sorting and arithmetic in the page.
- Links and `openLink(url)` open http, https and mailto addresses outside the widget, again only after a click.

## Scripts and libraries

Scripts, styles and fonts load only from cdnjs.cloudflare.com, esm.sh, cdn.jsdelivr.net, unpkg.com, fonts.googleapis.com and fonts.gstatic.com; anything else is blocked. Put a library's `<script src>` before the inline script that uses it. Order HTML as a short `<style>`, then the content, then scripts. Validate input in submit handlers and show errors inline in 13px `--text-danger`.

## Modules

Call read_me with the modules that fit: `diagram`, `mockup`, `interactive`, `data_viz`, `chart`, `art`, `elicitation`.

## Module: diagram

SVG setup: `<svg viewBox="0 0 680 H" width="100%" xmlns="http://www.w3.org/2000/svg" role="img">`, with H just tall enough for the content. Put arrow markers in `<defs>` first.

Classes the page defines:

- Text: `t` (14px primary), `ts` (12px secondary), `th` (14px, weight 500). Every `<text>` gets one of these.
- Shapes: `box` (neutral fill, strong hairline), a ramp class such as `c-blue` on a shape or on a `<g>` holding a shape and its text, `node` for a clickable group (pointer cursor and hover).
- Lines: `arr` for connectors (add `marker-end`), `leader` for dashed callout lines.

Kinds:

- Flowchart: steps top to bottom or left to right, boxes about 140px wide and at most four in a row, labels of at most five words, `rx="4"`.
- Structure: containers as large `box` rects with child boxes inside, a `th` label at the container's top left.
- Illustration: simple flat shapes for a mechanism, with `leader` lines to `ts` labels.

Make nodes that deserve more detail a `node` group whose click calls `sendPrompt` with a question about that node.

## Module: mockup

UI mockups, cards, forms and dashboards in HTML. Cards are `--surface-2` with a 0.5px `--border` and 12px corners on transparent ground. Metric cards show a 13px `--text-secondary` label over a 24px value. Lay out with CSS grid or flex and `--gap-*`; mockups of windows or phones sit in a bordered frame of fixed width. A modal mockup goes inside an in-flow dimmed `<div>` with a min-height, never a fixed overlay.

## Module: interactive

Explainers and tools with controls: sliders, toggles and buttons that change a diagram or numbers in place. Lay out controls above the output, each with a visible label and current value. Update in the input event handler with no reloads, and keep every state visible in the page instead of hidden tabs. Comparison widgets put options side by side in equal columns with the same rows.

## Module: data_viz

Tables and small multiples in HTML: right-align numbers, use `--font-mono` only for codes, thin `--border` row rules, no zebra fills. Inline bars are `<div>`s sized by percentage on a `--bg-neutral` track. Sort and filter in the page.

## Module: chart

Charts with Chart.js from cdnjs (`https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.min.js`) or D3. Wrap the canvas in a `<div>` with an explicit height and set `maintainAspectRatio: false`. Read colors at runtime with `getComputedStyle(document.documentElement).getPropertyValue('--text-secondary')` so axes and labels follow the mode. Use ramp shades (`--c600` light, `--c200` dark, set on a wrapper with a `c-*` class) for series. No chart title inside the widget; the reply text names it.

## Module: art

Illustration and generative art in SVG, or canvas with a script. Flat fills from the ramps, no gradients or filters. Keep the background transparent unless the piece needs a scene, and then draw it inside the art's own rounded frame. Animation uses CSS or `requestAnimationFrame` and respects `prefers-reduced-motion`.

## Module: elicitation

Forms that collect what you need before acting. Ask only what you can't infer from the conversation. Each question is one short sentence; choices are buttons or radio cards when there are a few options and a select when there are many. Prefill your best guess. One submit button at the bottom builds a single message and sends it with `sendPrompt`, then disables itself and shows what was sent. Validate before sending.
