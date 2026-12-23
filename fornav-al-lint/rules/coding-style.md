# AL coding style (fornav-al-lint plugin)

This repo is an AL (Business Central) project. The fornav-al-lint plugin checks every `.al` file Claude edits:

- After each edit, regex rules (AL001–AL011) run on the changed lines.
- When Claude stops, the app is compiled with `alc.exe` and the repo's ruleset (`al.ruleSetPath`, or the plugin baseline). Every compile error is reported, plus every analyzer warning and regex finding in the touched files, old code included (Boy Scout Rule). A few rules (AA0150, AA0215, AL003, and any listed in `.claude/al-lint.json` `changedLinesOnly`) only apply to changed lines, because fixing them in old code can break callers, personalizations or API clients.
- Fix every finding. When a finding is a false positive, or the fix would be a breaking change, say so to the user instead of working around it.
- The repo's own CLAUDE.md wins where it differs from this text.

## Rules the lint checks

- Variables and parameters start with a capital letter. JSON variables start with a lower-case `j` (`jToken`, `jObject`); loop counters `i`, `j`, `k` are lower-case. (AL005, AL006)
- Temporary records start with `Temp`; non-temporary ones never do. (AA0073, AA0237)
- Labels end in `Msg`, `Tok`, `Err`, `Qst`, `Lbl` or `Txt`. (AA0074)
- Repeaters are named `Repeater`, not `Control1`. (AL003)
- File name = object name without the app's affix and without non-alphanumeric characters + `.<ObjectType>.al`; extensions use `TableExt`, `PageExt`, `EnumExt`. Never name a file after its folder. (AA0215, new files)
- `begin`/`end` only around more than one statement; `()` after every method call. (AA0005, AA0008)
- No `continue` unless every supported runtime has it; wrap the loop body in `if ... then begin ... end`. (AL001)
- A field's `OnValidate` with more than one statement calls a `local procedure Validate<FieldName>()` that holds the logic. A single statement stays in the trigger. (AL010)
- `#` + digit is a placeholder in format strings, like `%1`. Put a hex colour such as `#000000` in its own `Locked` label and pass it as a `%n` value. (AL002, AA0131)
- `StrSubstNo` format strings are labels; labels with placeholders get a `Comment`. (AA0217, AA0470)
- No unused variables or local methods, no commented-out code, variables ordered by type, tooltips on page fields and actions. (AA0137, AA0206, AA0228, AL008, AA0021, AA0218)
- **Fix warnings, don't suppress them.** A `#pragma warning disable` is only for code that can't be fixed (e.g. the fix is a breaking change) and names its reason: `#pragma warning disable AA0xxx // reason`. Never suppress AA0131, AA0139, AA0181 or AA0205: they point at real bugs. A "Warning cleanup. Please consider..." comment is not a reason. When you touch a file, check its suppressions: remove the pragma, look at what the warning reports, and fix it. Example: `AA0139` on `MailManagement.ValidateEmailAddressField("E-Mail")` means a `Text` result can overflow the `Text[80]` field. (AL011)

## Judgment rules (not checked by a tool)

- **Check before you use.** Grep for a field, method or symbol before referencing it; for standard BC tables, look at how the repo already uses them. Check on Microsoft Learn that a method exists on the oldest BC version the app supports.
- **Early exits.** Handle the found/done case first and `exit`, then write the fallback at the top level. Don't keep a result in a variable just to test it in a nested `if`.
- **`Result` return value.** A function that builds its output step by step declares a named return value `Result` and assigns it, with no trailing `exit`. Never reuse an input variable for the output.
- **Existence checks** use `IsEmpty()`, not `FindFirst()`/`FindSet()`, when nothing from the record is read afterwards.
- **Assignments** stand on their own line, never inside a condition or expression.
- **Record procedures read their own fields.** Never `Rec.Method(Rec.Field)`. If a caller has another value in mind, pass the record.
- **No globals for setup values.** Read the setup record with `Get()` where it's needed and pass values on as parameters. Keep globals to a minimum; AL suits a functional style.
- **`Try` prefix** only on real try functions that catch an error. A Boolean-returning finder is `Get...`/`Find...`.
- **No `[TryFunction]` wrapper** when the call already returns a Boolean (`XmlNodeList.Get`, `Evaluate`). TryFunctions make debugging harder.
- **One job per procedure, but no lasagna code.** Don't split off a helper with one caller when the merged procedure stays a reasonable length.
- **Minimal comments.** Descriptive names instead of comments that restate the code; `/// <summary>` only on public procedures.
