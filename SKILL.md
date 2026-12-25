---
name: research-html-cloudflare
description: >-
  Research a technical topic against verified sources, synthesize the findings
  into a polished self-contained HTML summary report, and publish it to
  Cloudflare (Cloudflare Workers *.workers.dev via an interactive
  zero-dependency script, or Cloudflare Pages notes when needed). Triggers:
  research report, summary HTML, publish report to Cloudflare, deploy HTML to
  Cloudflare Workers/Pages, 调研报告, 总结成 HTML, 发布到 Cloudflare.
---

# Research → Self-Contained HTML → Cloudflare Publish

Use this workflow when asked to investigate a question/tool/product, summarize the findings into a clean standalone HTML document, and publish it online via Cloudflare.

## Phase 1: Research & Fact Verification

1. **Inspect local ground truth first** (when the topic involves a locally installed CLI, repo, or service): check `--version`, `--help`, subcommands, and config lists without printing secret values.
2. **Read primary sources**: fetch the exact reference URLs the user shared and upstream docs/source code (via `web-search` skill or `curl`).
3. **Track exact state**: record versions tested, local machine status (without leaking tokens/credentials), and concrete evidence. Do not fill gaps with assumptions—mark anything unverified explicitly.
4. **Synthesize clearly before building HTML** (or in parallel if the user already asked straight for the HTML): answer the core question directly, show actionable commands/configs, compare options in a table, and explain underlying architectural differences.

## Phase 2: Build a Single Self-Contained HTML Summary

Save to the working directory with a descriptive slug (for example `<topic>-summary.html`).

### Design & Engineering Requirements
- **Zero external dependencies**: inline all CSS, JS, and SVG diagrams so the page works offline and loads instantaneously.
- **Readable visual hierarchy**:
  - Sticky top navigation bar with section anchors and theme toggle (persisted in `localStorage`, defaulting to `prefers-color-scheme`).
  - Hero card with conclusion badge, versions/date metadata, lead summary, and a compact KPI/status strip (3–4 cards).
  - Numbered content sections (`<section class="card">`): findings/usage, step-by-step or priority ordering, advanced notes/caveats, comparison table, and an inline `<svg>` diagram when comparing architectures or request flows.
  - Footer listing exact verified sources (local commands, upstream files, reference URLs).
- **Usability touches**:
  - Responsive layout (desktop, tablet, mobile) and `@media print` rules.
  - Code blocks with header label and one-click copy button (`navigator.clipboard.writeText`).
  - Active section highlighting via `IntersectionObserver`.
  - Clean light and dark theme CSS custom properties.

### HTML Validation
Before publishing, verify:
1. No unintended duplicate sections or broken tags.
2. Inline JavaScript syntax passes (when `node` is installed):
   ```bash
   python3 -c '
   import re, subprocess
   text = open("<path-to-html>", encoding="utf-8").read()
   m = re.search(r"<script>(.*?)</script>", text, re.S)
   assert m, "missing inline script"
   subprocess.run(["node", "--check"], input=m.group(1).encode("utf-8"), check=True)
   print("JS syntax OK")
   '
   ```

## Phase 3: Publish to Cloudflare

> **Default method (`*.workers.dev`)**: For a single standalone HTML file, use the bundled interactive script `scripts/deploy-cf-worker.sh` to deploy as a **Cloudflare Worker** via the REST API. It requires only `bash` and `python3` (no `wrangler`, `npm`, or build step).
>
> **Cloudflare Pages note (`*.pages.dev`)**: If the user specifically needs a multi-asset **Cloudflare Pages** project (`*.pages.dev`), Direct Upload requires a Pages API token (`Account → Cloudflare Pages → Edit`) and either `wrangler pages deploy` or the Pages Direct Upload REST API.

### Security Rules (Mandatory)
- **Never** ask the user to paste API Tokens or Global API Keys directly into chat.
- Always hand them the interactive script so credentials are read silently (`read -r -s`), never echoed, never persisted to disk, and never passed on the command line (avoiding `ps` leakage).
- Clean credential input (strip ANSI bracketed-paste escapes, whitespace/CR/LF, and accidental outer quotes) and reject control/non-ASCII characters.
- Never log secret values—only safe metadata (character count and detected auth mode).

### Guiding the User to Create a Minimal API Token
When the user needs a Cloudflare API Token:
1. Open Cloudflare Dashboard → **User settings → API credentials → API tokens** → **`+ Create token`**.
2. Recommend either:
   - **Custom token (least privilege)**:
     - `Account` → `Account Settings` → **`Read`** (for account auto-discovery)
     - `Account` → `Workers Scripts` → **`Edit`** (for deploying the Worker and enabling `workers.dev`)
     - **Account Resources**: `Include` → target account (or `All accounts`)
   - **`Edit Cloudflare Workers` template**:
     - On Cloudflare's **Policies** UI, edit **`Account policy`** (pencil icon) and explicitly pick the resource (e.g. `Default account` or `All accounts`)—the `Include` list can start empty!
     - Delete **`Zone policy`** (trash icon) unless binding a custom domain.
     - Keep `User policy` as default and optionally set a **Token expiration** (e.g. 7 or 30 days).
3. Copy the token immediately (shown once).

### Running the Deployment Script
Run the bundled script (or copy it into the working directory if convenient):

```bash
~/.agents/skills/research-html-cloudflare/scripts/deploy-cf-worker.sh <path-to-html> [worker-name]
```

Prompts:
1. **Cloudflare Email**: press **Enter** to leave blank when using an **API Token**; enter login email when using a **Global API Key** (supports legacy 37-char hex and newer formats; non-prefixed keys fall back to Bearer if needed).
2. **Global API Key or API Token**: paste silently (no echo). The script automatically detects `Authorization: Bearer` vs `X-Auth-Email`/`X-Auth-Key`.
3. **Worker name**: lowercase alphanumeric and hyphens only.

The script will:
1. Verify credentials and select the account (auto-select if only one; interactive picker via terminal stdin if multiple).
2. Check or create the account's `workers.dev` subdomain.
3. JSON-encode the HTML safely into an ES Module Worker (`worker.js`) and upload via `PUT /accounts/{id}/workers/scripts/{name}`.
4. Enable the `workers.dev` route via `POST /accounts/{id}/workers/scripts/{name}/subdomain`.
5. Print the live URL (`https://<worker-name>.<subdomain>.workers.dev`) and run an HTTP probe.

### Common Troubleshooting
- **`HTTP 400 · 6003: Invalid request headers`** (often with `6103: Invalid format for X-Auth-Key header`):
  - The user pasted an API Token while using Global API Key mode (`X-Auth-Key`), or pasted stray whitespace/escape sequences.
  - Note: on the left sidebar of Cloudflare settings, **API tokens** and **API keys** (Global API Key) are separate pages. Prefer API Token with email left blank.
- **Script prints `error_chain` details**: inspect exact code/message without asking the user to share their key.
- **Probe returns DNS/connection error right after first deploy**: newly created `workers.dev` routes can take a few seconds to propagate; ask the user to refresh after ~30 seconds.

## Verification Checklist
- [ ] HTML contains accurate, source-backed content with verified versions/commands.
- [ ] Standalone HTML has no external CDN dependencies and passes inline JS syntax check.
- [ ] Deployment script ran cleanly via interactive terminal input (no secrets in chat history).
- [ ] Live `https://<worker-name>.<subdomain>.workers.dev` URL responds with `HTTP 200` and `text/html; charset=utf-8`.
