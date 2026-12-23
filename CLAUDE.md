# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A self-hosted Claude Code plugin marketplace for FORNAV AL development. It defines two installable plugins that add skills to Claude Code sessions used for Business Central / AL extension work.

## Installing into a Claude Code session

```text
/plugin marketplace add https://github.com/boyum-solutions/ForNav.Claude
/plugin install fornav-al-reports@fornav-claude-plugins
/plugin install fornav-al-tools@fornav-claude-plugins
/plugin install fornav-al-lint@fornav-claude-plugins
```

`fornav-al-lint` (prototype) has no skills; it ships hooks that run by themselves in any repo with an `app.json`. See README.md for how it works and its per-repo `.claude/al-lint.json` settings.

Once installed, skills auto-trigger on relevant context, or can be invoked directly:

- `/fornav-al-reports:fornav-al-reports` — FORNAV report integration guidance and scaffolding
- `/fornav-al-reports:fornav-zugferd-customization` — ZUGFeRD/XRechnung/Factur-X e-invoice XML customization via `OnAfterDocument2InvoiceDescriptor`
- `/fornav-al-tools:fornav-extract-layout` — extract DataContract/layout JSON from a FORNAV `.docx`

## Repository structure

```text
.claude-plugin/marketplace.json          # Marketplace definition — lists plugins and their source dirs
fornav-al-reports/
  .claude-plugin/plugin.json             # Plugin manifest (name, version, author)
  skills/fornav-al-reports/
    SKILL.md                             # Skill definition (frontmatter triggers + full guidance)
    reference/events-catalog.md          # Less-common integration events (email, e-invoicing, splitters)
    reference/layout-storage.md          # Report Layout List vs Tenant Report Layout, ReadDataContract overloads
    templates/
      event-subscriber-temptable.al      # Copy-ready AL for the OnFillTemporaryTable pattern
      direct-usetemporary-dataitem.al    # Copy-ready AL for the UseTemporary DataItem pattern
  skills/fornav-zugferd-customization/
    SKILL.md                             # Skill definition — ZUGFeRD/XRechnung/Factur-X e-invoice XML customization
    reference/object-model.md            # InvoiceDescriptor child-record model, BC22 Insert/Modify split, worked example
fornav-al-tools/
  .claude-plugin/plugin.json             # Plugin manifest
  skills/fornav-extract-layout/
    SKILL.md                             # Skill definition
  skills/fornav-translate/
    SKILL.md                             # Skill definition
    scripts/check-translations.ps1       # Read-only pre-check / post-import verify helper (pwsh)
fornav-al-lint/
  .claude-plugin/plugin.json             # Plugin manifest
  hooks/hooks.json                       # SessionStart / UserPromptSubmit / PostToolUse / Stop hooks → scripts/al-lint.ps1
  scripts/al-lint.ps1                    # Regex rules + alc compile; reads the repo's .claude/al-lint.json
  rules/coding-style.md                  # Added to context at session start (keep under 10,000 characters)
  rulesets/baseline.ruleset.json         # Ruleset for repos without al.ruleSetPath
```

## Plugin / skill anatomy

- **`marketplace.json`** — root index; each entry has `name`, `source` (relative dir), `description`, `version`.
- **`plugin.json`** — per-plugin identity; fields: `name`, `version`, `description`, `author`.
- **`SKILL.md`** — the main artifact; YAML frontmatter (`name`, `description`) controls when the skill auto-triggers. The body is the instruction set Claude reads when the skill activates.
- **`hooks/hooks.json`** — hooks that run automatically while the plugin is enabled; commands refer to the plugin folder as `${CLAUDE_PLUGIN_ROOT}`. A plugin's own `CLAUDE.md` is not loaded, so always-on instructions go through a SessionStart hook (`additionalContext`) or a skill.
- **`templates/`** and **`reference/`** — supporting files that SKILL.md references by relative path; they're loaded on demand, not automatically.

## Domain context

**FORNAV** is a report-layout-designer product for Business Central. These plugins target AL developers writing *extensions that consume or extend* FORNAV — not FORNAV's own product source (`ForNav.ReportPack`).

Key concepts carried in the skills:

- The primary integration point is `Codeunit::"ForNAV TempTable"` → event `OnFillTemporaryTable` (public `[IntegrationEvent]`). The older `OnForNAVFillTemporaryTableForNAV` is `[Obsolete]` since FORNAV 8.2; the third event `OnFillTemporaryTableInternal` is `[InternalEvent]` and not subscribable from outside the extension.
- FORNAV's reserved app ID range: **6188471–6189470** and publisher prefix `ForNAV` — never use these in customer/partner extensions.
- ZUGFeRD/e-invoicing customization goes through `Codeunit::"ForNAV eDocument Interface"` → event `OnAfterDocument2InvoiceDescriptor` (`[IntegrationEvent]`); see `skills/fornav-zugferd-customization/`.
- Layouts live in two separate BC system tables — `Report Layout List` (built-in) and `Tenant Report Layout` (custom/tenant-uploaded) — merged by `Codeunit "ForNAV Report Layout Mgt.".CreateBuffer`; see `reference/layout-storage.md`.

## Adding or modifying skills

1. To add a new skill to an existing plugin, create a subdirectory under `skills/` (e.g. `fornav-al-tools/skills/fornav-new-skill/`) with a `SKILL.md`. The frontmatter `description` field is what Claude uses to decide when to auto-trigger the skill — write it as a precise trigger condition, not a general description. **Every skill in this marketplace is prefixed `fornav-`** (directory name and frontmatter `name` both) — it distinguishes these from the user's personal skills in `~/.claude/skills/` (which use a `red-` prefix) and signals the skill ships as part of the FORNAV plugin rather than a one-off personal convenience.
2. To add a new plugin, create its directory with `.claude-plugin/plugin.json` and a `skills/` tree, then register it in `.claude-plugin/marketplace.json`.
3. Templates and reference files are plain text/AL/Markdown — reference them from `SKILL.md` with relative paths. They are not auto-loaded; `SKILL.md` must explicitly instruct Claude to read them when needed.

## Keeping README.md in sync

After any change that adds, removes, or renames a plugin, skill, template, or reference file — **always update `README.md`** to reflect the change. Specifically:

- If a skill is added or removed: update the plugins table, the skills reference section (name, auto-trigger condition, manual invocation command, and what it covers), and the repository layout tree.
- If a skill's trigger condition or behaviour changes materially: update its entry in the skills reference section.
- If a plugin is added or removed: update the plugins table, add/remove its skills reference section, update the install commands, and update the repository layout tree.
- If a template or reference file is added or removed: update the repository layout tree and any skill description that references it.
