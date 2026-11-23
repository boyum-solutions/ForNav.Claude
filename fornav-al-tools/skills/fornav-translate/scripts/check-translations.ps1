<#
.SYNOPSIS
  Pre-checks and post-import verification for the fornav-translate skill.

.DESCRIPTION
  -Mode Precheck  (before export)
     * exactly one *.g.xlf in the folder
     * every translation-*.xlf has a full culture name (es-ES, not es) in target-language
     * not both es-ES and es-ES_tradnl present
     * per language: English source strings that have more than one distinct translation
       (the JSON round-trip keeps only one of them)
  -Mode Verify    (after import, needs -BackupPath)
     * per language: targets changed / lost compared with the backup, by trans-unit id
     * per language: count of empty or missing targets
     * placeholders (%1, %2, #1## ...) in source that are missing from the target

  Read-only: never modifies files. Exit code 1 when blocking problems are found.

.EXAMPLE
  pwsh -NoProfile -File check-translations.ps1 -Mode Precheck -TranslationsPath "C:\proj\Translations"
  pwsh -NoProfile -File check-translations.ps1 -Mode Verify -TranslationsPath "C:\proj\Translations" -BackupPath "C:\scratch\Translations.bak"
#>
param(
    [Parameter(Mandatory)][ValidateSet('Precheck', 'Verify')][string]$Mode,
    [Parameter(Mandatory)][string]$TranslationsPath,
    [string]$BackupPath
)

$ErrorActionPreference = 'Stop'
$problems = 0

function Get-Units([string]$file) {
    [xml]$x = Get-Content -Raw -LiteralPath $file -Encoding UTF8
    $lang = $x.SelectSingleNode("//*[local-name()='file']").GetAttribute('target-language')
    $units = [ordered]@{}
    foreach ($u in $x.SelectNodes("//*[local-name()='trans-unit']")) {
        $src = $u.SelectSingleNode("*[local-name()='source']")
        $tgt = $u.SelectSingleNode("*[local-name()='target']")
        $units[$u.GetAttribute('id')] = [pscustomobject]@{
            Source = if ($src) { $src.InnerText } else { '' }
            Target = if ($tgt) { $tgt.InnerText } else { $null }
        }
    }
    [pscustomobject]@{ Lang = $lang; Units = $units }
}

function Get-Placeholders([string]$s) {
    @([regex]::Matches($s, '%\d+|#\d+#*') | ForEach-Object { $_.Value -replace '#+$', '#' } | Sort-Object -Unique)
}

$langFiles = @(Get-ChildItem -LiteralPath $TranslationsPath -Filter 'translation-*.xlf' -File)

if ($Mode -eq 'Precheck') {
    $gx = @(Get-ChildItem -LiteralPath $TranslationsPath -Filter '*.g.xlf' -File)
    if ($gx.Count -ne 1) {
        "ERROR  expected exactly one *.g.xlf in '$TranslationsPath', found $($gx.Count). The language files must sit next to the .g.xlf the compiler writes (<project>\Translations)."
        $problems++
    }

    $langs = @()
    foreach ($f in $langFiles) {
        $d = Get-Units $f.FullName
        $langs += $d.Lang
        $valid = $true
        try { $null = [cultureinfo]::GetCultureInfo($d.Lang) } catch { $valid = $false }
        if (-not $valid -or $d.Lang -notmatch '^[a-z]{2,3}-[A-Za-z]{2,}') {
            "ERROR  $($f.Name): target-language='$($d.Lang)' is not a full culture name (e.g. es-ES). The export will throw 'Culture is not supported'. Rename file and attribute."
            $problems++
        }

        $conflicts = $d.Units.Values | Where-Object { $_.Target } |
            Group-Object Source -CaseSensitive |
            Where-Object { @($_.Group.Target | Sort-Object -Unique -CaseSensitive).Count -gt 1 }
        foreach ($c in $conflicts) {
            $vals = ($c.Group.Target | Sort-Object -Unique -CaseSensitive | ForEach-Object { "'$_'" }) -join ', '
            "WARN   $($f.Name): '$($c.Name)' has different translations: $vals. Only one survives the round-trip."
        }
    }
    if (($langs -contains 'es-ES') -and ($langs -contains 'es-ES_tradnl')) {
        "ERROR  both es-ES and es-ES_tradnl files exist. They merge under the ESN key on export; keep only one."
        $problems++
    }
    if ($problems -eq 0) { "OK     no blocking problems in $($langFiles.Count) language file(s). Review any WARN lines above." }
}
else {
    if (-not $BackupPath) { throw '-BackupPath is required for -Mode Verify' }
    foreach ($f in $langFiles) {
        $new = Get-Units $f.FullName
        $bakFile = Join-Path $BackupPath $f.Name
        $changed = 0; $lost = 0
        if (Test-Path -LiteralPath $bakFile) {
            $old = Get-Units $bakFile
            foreach ($id in $old.Units.Keys) {
                $o = $old.Units[$id].Target
                if (-not $o) { continue }
                $n = if ($new.Units.Contains($id)) { $new.Units[$id].Target } else { $null }
                if (-not $n) { $lost++; "LOST   $($f.Name) [$id] '$($old.Units[$id].Source)': had '$o'" ; $problems++ }
                elseif ($n -cne $o) { $changed++; "CHANGE $($f.Name) [$id] '$($old.Units[$id].Source)': '$o' -> '$n'" }
            }
        }
        else { "NEW    $($f.Name) (no backup to compare)" }

        $empty = @($new.Units.Values | Where-Object { -not $_.Target }).Count
        foreach ($id in $new.Units.Keys) {
            $u = $new.Units[$id]
            if (-not $u.Target) { continue }
            $missing = @(Get-Placeholders $u.Source | Where-Object { $_ -notin (Get-Placeholders $u.Target) })
            if ($missing.Count) { "PLACEH $($f.Name) [$id] '$($u.Source)' -> '$($u.Target)': missing $($missing -join ', ')"; $problems++ }
        }
        "SUMMARY $($f.Name) ($($new.Lang)): $($new.Units.Count) units, $empty empty, $changed changed, $lost lost"
    }
}

exit [int]($problems -gt 0)
