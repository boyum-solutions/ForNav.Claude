---
name: fornav-translate
description: Use when asked to translate an AL Business Central extension, fill in or update .xlf translations, or add a new language to a project's Translations folder — using the ForNAV cmdlet's JSON round-trip so Claude can edit the translations directly instead of a human editing Excel. Covers exporting captions to JSON, filling target-language values, and importing back to .xlf.
---

# Translate an AL project via the ForNAV JSON round-trip

The ForNAV cmdlet module can round-trip translations through **JSON** (not just Excel).
JSON is plain text, so Claude can read the export, fill in the missing target-language
values itself, and import the result back — no human-in-Excel step needed.

Cmdlets used (from `ForNav.Cmdlet.dll`):
- `Invoke-ExportTranslationFromXlfToJson -FromXlf <glob> -ToJson <file>`
- `Invoke-ImportTranslationFromJsonToXlf -FromXlf <g.xlf> -FromJson <file> -ToXlf <folder>`

Helper script (in this skill's directory): `scripts/check-translations.ps1`. It's read-only
and runs in `pwsh`. `-Mode Precheck` runs before the export and `-Mode Verify` after the
import (see Steps 4 and 8).

## ⚠️ Hard requirements — read first

1. **Pick the PowerShell host that matches the cmdlet version** (see Step 1):

   | ForNAV cmdlet version | Host | Why |
   | --- | --- | --- |
   | **9.x and later** (current) | **PowerShell 7.6+** (`pwsh`) | DLL targets .NET 10. Under `powershell.exe` the import fails with `Could not load file or assembly 'System.Runtime, Version=10.0.0.0 ...'`. |
   | **8.x and earlier** (legacy) | **Windows PowerShell 5.1** (`powershell.exe`) | DLL targets .NET Framework. Under `pwsh` it fails with `Method not found: 'System.Security.Policy.Evidence System.AppDomain.get_Evidence()'`. |

   The command examples below use `pwsh`. For a legacy (8.x or earlier) cmdlet, run the
   same cmdlet commands with `powershell.exe` in its place. Pass the module and cmdlet
   **inline via `-Command`**. Do not use `-ExecutionPolicy Bypass`: it isn't needed, and it
   overrides endpoint security.

2. **The project must emit a `.g.xlf`.** That requires `"TranslationFile"` in the
   `features` array of `app.json`. The import uses `<AppName>.g.xlf` as the key source,
   so it must be current (see Step 2).

3. **The language files must sit next to the `.g.xlf` the compiler writes**, i.e. in
   `<project>\Translations\`, where `<project>` is the folder holding `app.json`. The
   compiler only packages translation files from there. A `Translations` folder anywhere
   else (e.g. one level up, beside the workspace) is **silently ignored**: the app builds
   and ships with no translations, and nothing warns you.

The module DLL is normally at `C:\Program Files\Reports ForNAV\ForNav.Cmdlet.dll`.
If it's elsewhere, locate it before starting. If it's not installed at all, tell the
user to install the ForNAV cmdlet from https://www.fornav.com/download/. Don't try to
download or install it yourself.

## Step 1 — Confirm prerequisites

- `app.json` contains `"TranslationFile"` in `features`. If not, tell the user this must
  be added (and the project rebuilt) before translations can be generated; stop.
- **Translations location:** find `<AppName>.g.xlf` under `<project>\Translations\`.
  Check that every `translation-*.xlf` is in that **same folder**. If language files live
  somewhere else, stop and tell the user that they aren't being packaged. Offer to move
  them next to the `.g.xlf`.
- Locate `ForNav.Cmdlet.dll`. If it's missing, stop and point the user to
  https://www.fornav.com/download/ to install it.
- **Check the cmdlet version** by reading the file version. This doesn't load the module,
  so it works from either shell:

  ```powershell
  pwsh -NoProfile -Command '(Get-Item "C:\Program Files\Reports ForNAV\ForNav.Cmdlet.dll").VersionInfo.FileVersion'
  ```

  If `pwsh` isn't installed, run the same command with `powershell.exe`.

  - **Major version 9 or higher:** use `pwsh`. If `pwsh` is missing or older than 7.6
    (`pwsh -v`), tell the user to install or update it (`winget install Microsoft.PowerShell`)
    and stop.
  - **Major version 8 or lower:** use `powershell.exe` for every cmdlet call in this run, and
    **show the user this upgrade notice** before you continue:

    > ℹ️ **ForNAV cmdlet upgrade available.** Your installed ForNAV cmdlet is version
    > `<version>`, which only runs in Windows PowerShell 5.1. ForNAV 9 and later run in
    > PowerShell 7 (`pwsh`), and that will be the only supported host going forward.
    > Download the latest ForNAV from https://www.fornav.com/download/. This translation
    > will continue using Windows PowerShell 5.1.

    Carry on with the translation; the notice is a heads-up, not a blocker. If `pwsh`
    isn't available either, do the Step 4 and Step 8 checks by reading the `.xlf` files
    directly instead of running the helper script.

## Step 2 — Refresh the generated `.g.xlf`

New or changed captions/tooltips only appear once the project is compiled. Build it so
`Translations/<AppName>.g.xlf` reflects the current source. Either:
- `AL: Package` in VS Code, or
- run the AL compiler directly, e.g.
  `alc.exe /project:"<proj>" /packagecachepath:"<proj>\.alpackages" /out:"<tmp>.app"`
  (the `alc.exe` sits beside `altool.exe` in the AL extension's `bin\win32` folder).

> When running `alc.exe` from a bash/MSYS shell, the `/out:` argument gets mangled by
> path conversion — run it from PowerShell with native Windows paths instead.

## Step 3 — Back up the Translations folder

The import **regenerates** the `translation-*.xlf` files. Copy `Translations/` to a
scratch location (e.g. `<scratch>\Translations.bak`). The backup is what Step 8 compares
against, and it lets you recover from a bad run.

## Step 4 — Pre-check the language files

```powershell
pwsh -NoProfile -File "<skill-dir>\scripts\check-translations.ps1" -Mode Precheck -TranslationsPath "<proj>\Translations"
```

Exit code 1 means a blocking problem. Fix every `ERROR` before exporting:

- **Short culture code** (`target-language="es"`, `"de"`, …): the export throws
  `Culture is not supported`. Rename the file **and** the `target-language` attribute to
  the full culture name the user intends (`translation-es.xlf` → `translation-es-ES.xlf`
  with `es-ES`). Ask the user which country is meant if it isn't obvious.
- **Both `es-ES` and `es-ES_tradnl`**: see the **Spanish (Spain) translations** section below.
- **More than one `.g.xlf` or none**: see Hard requirement 3.

`WARN` lines list **conflicts**: an English source string that has different translations
in different trans-units of the same language. The JSON is keyed by the English text, so
only **one** translation per string survives the round-trip and the others are silently
replaced. Real examples include Finnish `ID`, Icelandic `Email`, and Danish `ID`. List the
conflicts for the user before editing anything. For each one, either accept a single
translation, or note the trans-unit id and re-apply the context-specific translation by
hand in the `.xlf` after Step 7.

## Step 5 — Export the current translations to JSON

```powershell
pwsh -NoProfile -Command 'Import-Module "C:\Program Files\Reports ForNAV\ForNav.Cmdlet.dll"; Invoke-ExportTranslationFromXlfToJson -FromXlf "<proj>\Translations\*.xlf" -ToJson "<scratch>\translations.json"'
```

The `*.xlf` glob pulls the `.g.xlf` (source keys) plus every existing
`translation-<locale>.xlf` (existing targets) into one JSON map.

## Step 6 — Fill the missing target-language values

The JSON is a flat map keyed by the **English source string**, with one entry per
language using **three-letter Windows language IDs** (`ENU`, `NLD`, `DEU`, `FRA`, …):

```json
{
  "Requested Delivery Date": { "ENU": "Requested Delivery Date", "NLD": "Gewenste leverdatum" },
  "Customer update provided": { "ENU": "Customer update provided", "NLD": "" }
}
```

- Entries whose target language (e.g. `NLD`) is **empty or missing** are the untranslated
  ones — usually the newly added captions/tooltips. Fill them in.
- To **add a new language**, add that language key (e.g. `"DEU": "..."`) to every entry.
- For **Spanish (Spain)** use the key **`ESN`**, never `ESP`. The ForNAV cmdlet maps
  `ESP` to a plain `translation-es.xlf` with no country (see the
  **Spanish (Spain) translations** section below).
- **Keep every placeholder** (`%1`, `%2`, …, and legacy `#1##`) from the English text in
  the translation. Their order may change, but none may go missing.
- Leave a stray `" "` (single-space) key alone — it comes from empty developer notes.
- Do not invent translations for a language you can't produce well; leave those for the
  user and say which entries remain empty.

**Terminology sources**, in priority order. When they disagree, the higher one wins:

1. **The app's own existing translations** (the current `translation-<locale>.xlf`). Stay
   consistent with what the app already says.
2. **The ForNAV ReportPack translations** (`*/Translations/*.xlf` in the ForNAV ReportPack
   source), if a local copy is available. Use them as the house glossary for report terms.
   They use `es-ES` culture names; that doesn't change the Spanish rules below.
3. **Business Central base-app captions** for standard fields (e.g. `Requested Delivery
   Date` → `Gewenste leverdatum` in nl-NL). For BC Dutch use `verkooporder` /
   `inkooporder` for sales/purchase order.

**Editing the JSON safely.** Keys can differ only in case (`Credit Note` vs
`Credit note`), and plain `ConvertFrom-Json` in PowerShell 7 throws on that. Use one of:
- `$j = Get-Content -Raw <file> | ConvertFrom-Json -AsHashtable` (case-sensitive ordered
  hashtable), then
  `$j | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8 <file>`.
- Python's `json` module, which is case-sensitive by default.
- Direct text edits with the Edit tool, for a handful of entries.

Never merge keys case-insensitively. Then verify that no intended entry still has an empty
target.

**Big batches.** For a large job (on the order of 100+ strings × several languages),
split the work by language group into 2–3 **parallel subagents** (e.g. Nordic, Romance,
Germanic). Give each subagent:
- its languages' missing entries,
- the existing `translation-<locale>.xlf` for each of its languages (for terminology),
- the terminology priority order above,
- the placeholder rule, with an instruction to check placeholders before returning,
- an instruction to return only a JSON fragment keyed by English string, then three-letter
  language ID.

Merge the fragments into the main JSON yourself, using the case-sensitive method above.

## Step 7 — Import the JSON back to .xlf

```powershell
pwsh -NoProfile -Command 'Import-Module "C:\Program Files\Reports ForNAV\ForNav.Cmdlet.dll"; Invoke-ImportTranslationFromJsonToXlf -FromXlf "<proj>\Translations\<AppName>.g.xlf" -FromJson "<scratch>\translations.json" -ToXlf "<proj>\Translations"'
```

`-FromXlf` is the **`.g.xlf`** (keys), `-FromJson` is your edited JSON (values), `-ToXlf`
is the `Translations` folder (regenerated `translation-<locale>.xlf` files land here).

- **`translation-en-US.xlf`:** the import writes one file per language key in the JSON,
  **including `ENU`**, so it also creates a `translation-en-US.xlf` (targets = source
  text). If the project didn't have that file before, delete it, or ask the user whether
  they want to keep it.
- **Reordering:** the import writes the trans-units in **`.g.xlf` order**. The first time
  this runs on hand-maintained or tool-generated language files, almost every line moves,
  which buries the real changes in the diff. Suggest that the user commit that
  normalisation separately. One way: do an export → import round-trip **with no edits**
  first, commit it as "normalise translation files", then do the real translation as a
  second commit.

## Step 8 — Verify

```powershell
pwsh -NoProfile -File "<skill-dir>\scripts\check-translations.ps1" -Mode Verify -TranslationsPath "<proj>\Translations" -BackupPath "<scratch>\Translations.bak"
```

For each language file, compared with the Step 3 backup by **trans-unit id**:
- `LOST`: a target that existed before is now empty. That always needs fixing.
- `CHANGE`: an existing target got a different value. Expected for the Step 4 conflicts;
  anything else is a mistake to look at.
- `PLACEH`: a placeholder from the source is missing in the target. Fix it.
- `SUMMARY`: unit count, **empty targets per language**, changed and lost counts. Empty
  targets should match what you deliberately left for the user.

Then:
- If Spanish (Spain) is included, check that `translation-es-ES.xlf` has
  `target-language="es-ES_tradnl"`, and that no stray `translation-es.xlf` was created.
- Re-apply any context-specific translations noted in Step 4, by trans-unit id.
- Report which strings were translated, the remaining empty counts, and any entries you
  want the user to review.

## Step 9 — Build and test

- **Full build, normal publish.** Incremental builds and **RAD publishing** don't pick up
  translation changes. Test with a full build (`AL: Package`) and a normal publish
  (F5 / Ctrl+F5), **not** RAD publish (Ctrl+Alt+F5). Otherwise the app looks
  untranslated even though the `.xlf` files are correct.
- Check that the build is clean, then switch the BC client language to spot-check a few
  captions.

## Spanish (Spain) translations

Spanish translations have caused problems in the past: files tagged `es-ES` didn't work
for every Spanish-speaking country, while `es-ES_tradnl` does. The likely reason is that
NAV/BC's Spanish language is LCID 1034 (`es-ES_tradnl`), and regional Spanish variants
fall back to it, but this hasn't been confirmed. The ForNAV cmdlet already handles it,
so follow these rules and don't work against it:

| Direction | ForNAV cmdlet behaviour (v9, tested) |
| --- | --- |
| Export `translation-es-ES.xlf` | JSON key `ESN` |
| Export `translation-es-ES_tradnl.xlf` | Also JSON key `ESN` |
| Import `ESN` | Writes `translation-es-ES.xlf` with `target-language="es-ES_tradnl"` |
| Import `ESP` | Writes `translation-es.xlf` with `target-language="es"` (no country). Wrong for BC, and the next export then fails with `Culture is not supported`. |
| `es-MX`, `es-AR`, … | Separate keys (`ESM`, `ESS`, …), no conflict |

- **Use `ESN` for Spain in the JSON, never `ESP`.** This is the reverse of Windows/.NET,
  where `ESN` = `es-ES` (LCID 3082) and `ESP` = `es-ES_tradnl` (LCID 1034). Don't "correct"
  it based on .NET culture data.
- **Keep `target-language="es-ES_tradnl"`** in the imported `translation-es-ES.xlf`. The
  file name says `es-ES` but the attribute says `es-ES_tradnl`. That's intended; don't
  change it back to `es-ES`.
- **Only one Spain file per project.** If both `es-ES` and `es-ES_tradnl` files exist,
  the export merges them under `ESN` and one set of values is lost. Ask the user which to
  keep before exporting.
