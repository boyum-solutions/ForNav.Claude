<#
    AL lint for Claude Code (Boy Scout Rule: every .al file Claude touches must end up clean).

    Runs as plugin hooks; does nothing in a repo without an app.json.
      -SessionStart  adds rules/coding-style.md to Claude's context.
      -PromptSubmit  UserPromptSubmit: hashes the .al files git shows as changed or new, so the user's own
                     edits are left alone and only Claude's changes this turn count as touched.
      (no switch)    PostToolUse after Edit/Write: regex rules on the changed lines; remembers the touched file.
      -Stop          when Claude finishes a turn: adds every .al file changed this turn by any tool (shell
                     scripts too), then compiles the app(s) of the touched files with alc.exe
                     and reports compile errors (any file), analyzer warnings and 'File' regex rules on
                     the whole touched file, and 'Lines' rules / $ChangedLinesOnly rules on changed lines.
    Findings go to stderr with exit 2, which Claude Code feeds back to Claude.

    Manual: al-lint.ps1 -Path <file or folder> [-AllLines]   (regex rules only)

    Per-repo settings: .claude/al-lint.json (all optional)
      {
        "compileProject":   "."                       app folder to compile (default: nearest app.json of each touched file)
        "ruleset":          "_ForNAV.ruleset.json"    default: al.ruleSetPath from .vscode/settings.json, else the plugin baseline
        "packageCachePath": ".alpackages"             default: al.packageCachePath, else <app>/.alpackages
        "disabledRules":    ["AL001"]
        "changedLinesOnly": ["AL007"]                 extra rule IDs checked on changed lines only
        "neverSuppress":    ["AA0139"]                warnings no '#pragma warning disable' may hide (AL011); default AA0131, AA0139, AA0181, AA0205
        "skipPaths":        { "AL008": ["[\\\\/]Core[\\\\/]Rendering[\\\\/]"] }
        "regexRules":       [ { "id", "scope": "File|Lines", "pattern", "notPattern", "caseSensitive", "message" } ]
      }
#>
param(
    [string[]]$Path,
    [switch]$AllLines,
    [switch]$Stop,
    [switch]$SessionStart,
    [switch]$PromptSubmit
)

$ErrorActionPreference = 'Stop'
$PluginRoot = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else { (Resolve-Path "$PSScriptRoot\..").Path }
$ProjectDir = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).Path }
$StateDir = if ($env:CLAUDE_PLUGIN_DATA) { $env:CLAUDE_PLUGIN_DATA } else { Join-Path ([System.IO.Path]::GetTempPath()) 'claude-al-lint' }
$MaxStopAttempts = 3

$AlTypes = 'Record|Code|Text|Integer|BigInteger|Decimal|Boolean|Date|Time|DateTime|Duration|Option|Guid|Char|Byte|' +
    'Codeunit|Page|Report|Query|XmlPort|Enum|Interface|Label|List|Dictionary|TextBuilder|InStream|OutStream|Blob|' +
    'RecordRef|FieldRef|KeyRef|RecordId|Variant|DateFormula|HttpClient|HttpContent|HttpRequestMessage|HttpResponseMessage|' +
    'HttpHeaders|XmlDocument|XmlElement|XmlNode|XmlNodeList|XmlAttribute|XmlNamespaceManager|ErrorInfo|Notification|' +
    'SecretText|FilterPageBuilder|Media|MediaSet|Dialog|File|TestPage|TestRequestPage'
# JSON types are left out on purpose: AL005 covers JSON variable names.
# Overflow, placeholder mismatch, FindSet without Next, uninitialized variable: suppressing these hides bugs.
$DefaultNeverSuppress = @('AA0131', 'AA0139', 'AA0181', 'AA0205')
$HexColourInFormat = '#[0-9][0-9A-Fa-f]{2}([0-9A-Fa-f]{3})?(?![0-9A-Za-z])'

# Scope File = whole touched file (on Stop); Lines = changed lines only (fixes that can break things outside the file).
$BuiltInRules = @(
    @{ Id = 'AL001'; Scope = 'File'; Pattern = '\bcontinue\s*;'
       Message = "Don't use 'continue' unless every supported runtime has it. Use 'if condition then begin ... end'." }
    @{ Id = 'AL002'; Scope = 'File'; Pattern = ":\s*Label\s+'[^']*$HexColourInFormat"; NotPattern = 'Locked\s*=\s*true'
       Message = "'#' + digit in a format label is a placeholder (e.g. a hex colour). Put the colour in its own Locked label and pass it as %n." }
    @{ Id = 'AL002'; Scope = 'File'; Pattern = "\b(StrSubstNo|Error|Message|Confirm)\(\s*'[^']*$HexColourInFormat"
       Message = "'#' + digit in a format string is a placeholder (e.g. a hex colour). Put the colour in its own Locked label and pass it as %n." }
    @{ Id = 'AL003'; Scope = 'Lines'; Pattern = '\brepeater\s*\(\s*Control\d+\s*\)'
       Message = "Name the repeater 'Repeater', not 'ControlN'." }
    @{ Id = 'AL005'; Scope = 'File'; Pattern = '(?<![\w"])(?!j[A-Z])\w+\s*:\s*Json(Token|Object|Array|Value)\b'; CaseSensitive = $true
       Message = "JSON variables start with a lower-case 'j' (jToken, jObject, jArray, jValue)." }
    @{ Id = 'AL006'; Scope = 'File'; Pattern = "^\s*(var\s+)?(?!(i|j|k|true|false)\s*:)(?!j[A-Z])[a-z]\w*\s*:\s*($AlTypes)\b"; CaseSensitive = $true
       Message = "Variables start with a capital letter (except i/j/k and jJson variables)." }
    @{ Id = 'AL006'; Scope = 'File'; Pattern = "\bprocedure\s+[\w""]+\((.*?;\s*)?(var\s+)?(?!(i|j|k)\s*:)(?!j[A-Z])[a-z]\w*\s*:\s*($AlTypes)\b"; CaseSensitive = $true
       Message = "Parameters start with a capital letter (except i/j/k and jJson parameters)." }
    @{ Id = 'AL008'; Scope = 'File'; Pattern = '^\s*//\s*\S.*(;|\bthen|\bbegin)\s*$'; IncludeComments = $true
       Message = 'Commented-out code: remove it (Boy Scout Rule).' }
)

function Get-LintConfig {
    $ConfigFile = Join-Path $ProjectDir '.claude/al-lint.json'
    if (Test-Path $ConfigFile) { return Get-Content $ConfigFile -Raw | ConvertFrom-Json }
    return [pscustomobject]@{}
}

# AL011: suppressed warnings. A '#pragma warning disable' hides what the analyzer would report, so it
# needs a reason, and warnings that point at real bugs (overflow, uninitialized variable, ...) may not be hidden.
function Get-PragmaRules($Config) {
    $Never = if ($null -ne $Config.neverSuppress) { @($Config.neverSuppress) } else { $DefaultNeverSuppress }
    $NeverPattern = if ($Never.Count -gt 0) { '\b(' + ($Never -join '|') + ')\b' } else { '(?!)' }
    $Disable = '^\s*#pragma\s+warning\s+disable'
    return @(
        @{ Id = 'AL011'; Scope = 'File'; Pattern = "$Disable\s+[^/]*$NeverPattern"
           Message = "Don't suppress $($Never -join ', '): these warnings point at real bugs. Remove the pragma (and its restore) and fix the code." }
        @{ Id = 'AL011'; Scope = 'File'; Pattern = "$Disable\s*(//.*)?$"
           Message = "A bare '#pragma warning disable' hides every warning. Remove it and fix the warnings, or name the ones you disable." }
        @{ Id = 'AL011'; Scope = 'File'; Pattern = "$Disable\s+\w"; NotPattern = "(//\s*(?!Warning cleanup\b)\S)|$NeverPattern"
           Message = "Suppressed warning without a reason. Remove the pragma and fix the warnings. Keep it only if the code can't be fixed (e.g. a breaking change), with the reason after it: '#pragma warning disable AA0xxx // reason'." }
    )
}

function Get-RegexRules($Config) {
    $Extra = @($Config.regexRules | Where-Object { $_ } | ForEach-Object {
        @{ Id = $_.id; Scope = $_.scope; Pattern = $_.pattern; NotPattern = $_.notPattern
           CaseSensitive = [bool]$_.caseSensitive; IncludeComments = [bool]$_.includeComments; Message = $_.message }
    })
    $Disabled = @($Config.disabledRules)
    return @($BuiltInRules + (Get-PragmaRules $Config) + $Extra | Where-Object { $Disabled -notcontains $_.Id })
}

function Test-IsAlRepo {
    return [bool](Get-ChildItem -LiteralPath $ProjectDir -Filter app.json -File -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Get-RelativePath([string]$FullPath) {
    return [System.IO.Path]::GetRelativePath($ProjectDir, $FullPath)
}

function Test-IsTracked([string]$FullPath) {
    git -C $ProjectDir ls-files --error-unmatch -- $FullPath 2>$null | Out-Null
    return $LASTEXITCODE -eq 0
}

function Get-ChangedLineNumbers([string]$File) {
    $Result = [System.Collections.Generic.HashSet[int]]::new()
    $FullPath = Join-Path $ProjectDir $File
    if (-not (Test-IsTracked $FullPath)) {
        $LineCount = @(Get-Content -LiteralPath $FullPath -Encoding UTF8).Count
        if ($LineCount -gt 0) { 1..$LineCount | ForEach-Object { [void]$Result.Add($_) } }
        return , $Result
    }
    foreach ($DiffLine in (git -C $ProjectDir diff -U0 HEAD -- $FullPath)) {
        if ($DiffLine -match '^@@ -\d+(,\d+)? \+(\d+)(,(\d+))? @@') {
            $Start = [int]$Matches[2]
            $Count = if ($Matches[4]) { [int]$Matches[4] } else { 1 }
            for ($n = $Start; $n -lt $Start + $Count; $n++) { [void]$Result.Add($n) }
        }
    }
    return , $Result
}

function Get-RegexRuleProblems([string]$File, [string[]]$Lines, $ChangedLines, $Config, [switch]$WholeFile) {
    $AllLineNumbers = 1..$Lines.Count
    $LinesOnly = @($Config.changedLinesOnly)
    foreach ($Rule in (Get-RegexRules $Config)) {
        $SkipPaths = @($Config.skipPaths.($Rule.Id))
        if ($SkipPaths | Where-Object { $_ -and $File -match $_ }) { continue }
        $UseWholeFile = $WholeFile -and $Rule.Scope -eq 'File' -and $LinesOnly -notcontains $Rule.Id
        $LineNumbers = if ($UseWholeFile) { $AllLineNumbers } else { $ChangedLines }
        foreach ($n in $LineNumbers) {
            $Line = $Lines[$n - 1]
            if (-not $Rule.IncludeComments -and $Line -match '^\s*//') { continue }
            $Hit = if ($Rule.CaseSensitive) { $Line -cmatch $Rule.Pattern } else { $Line -match $Rule.Pattern }
            if ($Hit -and $Rule.NotPattern -and $Line -match $Rule.NotPattern) { $Hit = $false }
            if ($Hit) { "{0}:{1} [{2}] {3}" -f $File, $n, $Rule.Id, $Rule.Message }
        }
    }
}

function Get-OnValidateProblems([string]$File, [string[]]$Lines, $LineNumbers, $Config) {
    if (@($Config.disabledRules) -contains 'AL010') { return }
    for ($t = 0; $t -lt $Lines.Count; $t++) {
        if ($Lines[$t] -notmatch '^(\s*)trigger\s+OnValidate\s*\(') { continue }
        $Indent = $Matches[1]
        $Begin = $t + 1
        while ($Begin -lt $Lines.Count -and $Lines[$Begin] -notmatch "^$Indent" + 'begin\s*$') { $Begin++ }
        $End = $Begin + 1
        while ($End -lt $Lines.Count -and $Lines[$End] -notmatch "^$Indent" + 'end;') { $End++ }
        $Touched = $false
        for ($k = $t + 1; $k -le $End + 1; $k++) { if ($LineNumbers -contains $k) { $Touched = $true } }
        if (-not $Touched) { continue }
        # One statement (local variables and pragmas allowed) is fine; more logic goes to Validate<FieldName>().
        $Body = @($Lines[($Begin + 1)..($End - 1)] | Where-Object { $_ -notmatch '^\s*((//|#).*)?$' })
        $Statements = @($Body | Where-Object { $_ -match ';\s*(//.*)?$' }).Count
        $HasControlFlow = [bool]($Body | Where-Object { $_ -match '^\s*(if|case|repeat|for|foreach|while|with|begin)\b' })
        if ($Statements -gt 1 -or $HasControlFlow) {
            "{0}:{1} [AL010] OnValidate with more than one statement: move the logic to a local procedure Validate<FieldName>() and call that." -f $File, ($t + 1)
        }
    }
}

function Get-RegexProblems([string]$File, $Config, [switch]$WholeFile, [switch]$All) {
    $FullPath = Join-Path $ProjectDir $File
    $Lines = @(Get-Content -LiteralPath $FullPath -Encoding UTF8)
    if ($Lines.Count -eq 0) { return }
    $ChangedLines = if ($All) { 1..$Lines.Count } else { Get-ChangedLineNumbers $File }
    $OnValidateLines = if ($WholeFile -or $All) { 1..$Lines.Count } else { $ChangedLines }

    Get-RegexRuleProblems $File $Lines $ChangedLines $Config -WholeFile:($WholeFile -or $All)
    Get-OnValidateProblems $File $Lines $OnValidateLines $Config
}

function Get-AppFolder([string]$File) {
    $Dir = Split-Path (Join-Path $ProjectDir $File) -Parent
    while ($Dir -and $Dir.Length -ge $ProjectDir.Length) {
        if (Test-Path (Join-Path $Dir 'app.json')) { return $Dir }
        $Dir = Split-Path $Dir -Parent
    }
    return $null
}

function Get-VsCodeSetting([string]$AppFolder, [string]$Name) {
    foreach ($Folder in @($AppFolder, $ProjectDir) | Select-Object -Unique) {
        $SettingsFile = Join-Path $Folder '.vscode/settings.json'
        if (-not (Test-Path $SettingsFile)) { continue }
        $Settings = try { Get-Content $SettingsFile -Raw | ConvertFrom-Json } catch { $null }
        $Value = $Settings.$Name
        if ($Value) { return @{ Value = $Value; Folder = $Folder } }
    }
    return $null
}

function Resolve-AppPath([string]$Folder, [string]$Value) {
    $Value = $Value -replace '\$\{workspaceFolder\}', $Folder
    if ([System.IO.Path]::IsPathRooted($Value)) { return $Value }
    return [System.IO.Path]::GetFullPath((Join-Path $Folder $Value))
}

function Get-RulesetPath([string]$AppFolder, $Config) {
    if ($Config.ruleset) { return Resolve-AppPath $ProjectDir $Config.ruleset }
    $Setting = Get-VsCodeSetting $AppFolder 'al.ruleSetPath'
    if ($Setting) { return Resolve-AppPath $Setting.Folder $Setting.Value }
    return Join-Path $PluginRoot 'rulesets/baseline.ruleset.json'
}

function Get-PackageCachePath([string]$AppFolder, $Config) {
    if ($Config.packageCachePath) { return Resolve-AppPath $ProjectDir $Config.packageCachePath }
    $Setting = Get-VsCodeSetting $AppFolder 'al.packageCachePath'
    if ($Setting) { return (@($Setting.Value) | ForEach-Object { Resolve-AppPath $Setting.Folder $_ }) -join ';' }
    return Join-Path $AppFolder '.alpackages'
}

function Get-AlBinFolder {
    $Extension = Get-ChildItem "$env:USERPROFILE\.vscode\extensions" -Directory -Filter 'ms-dynamics-smb.al-*' -ErrorAction SilentlyContinue |
        Sort-Object { [version]($_.Name -replace '^ms-dynamics-smb\.al-', '') } | Select-Object -Last 1
    if (-not $Extension) { throw 'AL Language extension (ms-dynamics-smb.al-*) not found under ~/.vscode/extensions.' }
    return Join-Path $Extension.FullName 'bin'
}

function Get-AnalyzerPaths([string]$Bin, [string]$AppFolder) {
    $Setting = Get-VsCodeSetting $AppFolder 'al.codeAnalyzers'
    $Names = if ($Setting) { @($Setting.Value) } else { @('${CodeCop}', '${UICop}') }
    foreach ($Name in $Names) {
        $Dll = switch ($Name) {
            '${CodeCop}' { 'Microsoft.Dynamics.Nav.CodeCop.dll' }
            '${UICop}' { 'Microsoft.Dynamics.Nav.UICop.dll' }
            '${AppSourceCop}' { 'Microsoft.Dynamics.Nav.AppSourceCop.dll' }
            '${PerTenantExtensionCop}' { 'Microsoft.Dynamics.Nav.PerTenantExtensionCop.dll' }
            default { $null }
        }
        if (-not $Dll) { continue }
        $WithSubfolder = Join-Path $Bin "Analyzers\$Dll"
        if (Test-Path $WithSubfolder) { $WithSubfolder } else { Join-Path $Bin $Dll }
    }
}

function Invoke-AlCompiler([string]$AppFolder, $Config) {
    $Bin = Get-AlBinFolder
    $Analyzers = @(Get-AnalyzerPaths $Bin $AppFolder) -join ','
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    $Arguments = @('/project:.', "/packagecachepath:$(Get-PackageCachePath $AppFolder $Config)", "/out:$(Join-Path $StateDir 'lint.app')",
        '/generatereportlayout-', "/ruleset:$(Get-RulesetPath $AppFolder $Config)")
    if ($Analyzers) { $Arguments += "/analyzer:$Analyzers" }
    Push-Location $AppFolder
    try { $Output = & (Join-Path $Bin 'alc.exe') @Arguments 2>&1 } finally { Pop-Location }
    foreach ($Line in $Output) {
        if ("$Line" -match '^(.+?)\((\d+),\d+\): (warning|error) (\w+): (.*)$') {
            $FullPath = if ([System.IO.Path]::IsPathRooted($Matches[1])) { $Matches[1] } else { Join-Path $AppFolder $Matches[1] }
            [pscustomobject]@{ File = Get-RelativePath $FullPath; Line = [int]$Matches[2]; Severity = $Matches[3]; Id = $Matches[4]; Message = $Matches[5] }
        } elseif ("$Line" -match '^error (\w+): (.*)$') {
            [pscustomobject]@{ File = Get-RelativePath $AppFolder; Line = 0; Severity = 'error'; Id = $Matches[1]; Message = $Matches[2] }
        }
    }
}

function Get-CompilerProblems([string[]]$TouchedFiles, $Config) {
    $LinesOnly = @('AA0150', 'AA0215') + @($Config.changedLinesOnly)
    $AppFolders = if ($Config.compileProject) { @(Resolve-AppPath $ProjectDir $Config.compileProject) }
                  else { @($TouchedFiles | ForEach-Object { Get-AppFolder $_ } | Where-Object { $_ } | Select-Object -Unique) }
    $ChangedLinesByFile = @{}
    foreach ($AppFolder in $AppFolders) {
        foreach ($Diagnostic in Invoke-AlCompiler $AppFolder $Config) {
            $IsTouched = $TouchedFiles -contains $Diagnostic.File
            $Report = $false
            if ($Diagnostic.Severity -eq 'error') {
                $Report = $true
            } elseif ($IsTouched -and $LinesOnly -notcontains $Diagnostic.Id) {
                $Report = $true
            } elseif ($IsTouched) {
                if (-not $ChangedLinesByFile.ContainsKey($Diagnostic.File)) { $ChangedLinesByFile[$Diagnostic.File] = Get-ChangedLineNumbers $Diagnostic.File }
                $Report = $ChangedLinesByFile[$Diagnostic.File].Contains($Diagnostic.Line)
            }
            if ($Report) { "{0}:{1} [{2}] {3}: {4}" -f $Diagnostic.File, $Diagnostic.Line, $Diagnostic.Id, $Diagnostic.Severity, $Diagnostic.Message }
        }
    }
}

function Get-State([string]$SessionId) {
    $StateFile = Join-Path $StateDir "$SessionId.json"
    if (Test-Path $StateFile) { return Get-Content $StateFile -Raw | ConvertFrom-Json -AsHashtable }
    return @{ Touched = @(); Attempts = 0 }
}

function Save-State([string]$SessionId, $State) {
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    $State | ConvertTo-Json | Set-Content (Join-Path $StateDir "$SessionId.json")
}

function Remove-State([string]$SessionId) {
    Remove-Item (Join-Path $StateDir "$SessionId.json") -ErrorAction SilentlyContinue
}

function Write-Problems([string]$Header, [string[]]$Problems) {
    [Console]::Error.WriteLine($Header)
    $Problems | ForEach-Object { [Console]::Error.WriteLine($_) }
}

function Invoke-SessionStart {
    $Context = Get-Content (Join-Path $PluginRoot 'rules/coding-style.md') -Raw -Encoding UTF8
    @{ hookSpecificOutput = @{ hookEventName = 'SessionStart'; additionalContext = $Context } } | ConvertTo-Json -Depth 3 -Compress
    exit 0
}

function Invoke-PostToolUse($HookInput) {
    $FilePath = $HookInput.tool_input.file_path
    if (-not $FilePath -or $FilePath -notlike '*.al' -or -not (Test-Path -LiteralPath $FilePath)) { exit 0 }
    $File = Get-RelativePath (Resolve-Path -LiteralPath $FilePath).Path
    if ($File.StartsWith('..')) { exit 0 }

    $State = Get-State $HookInput.session_id
    if ($State.Touched -notcontains $File) { $State.Touched = @($State.Touched) + $File }
    Save-State $HookInput.session_id $State

    $Problems = @(Get-RegexProblems $File (Get-LintConfig))
    if ($Problems.Count -eq 0) { exit 0 }
    Write-Problems 'AL lint found problems in the lines you changed. Fix them, or tell the user if a finding is a false positive:' $Problems
    exit 2
}

function Get-DirtyAlFileHashes {
    $Result = @{}
    $Files = @(git -C $ProjectDir diff --name-only --relative -z HEAD -- '*.al' 2>$null) +
             @(git -C $ProjectDir ls-files --others --exclude-standard -z -- '*.al' 2>$null)
    foreach ($Name in ($Files -join "`0").Split("`0", [System.StringSplitOptions]::RemoveEmptyEntries)) {
        $FullPath = [System.IO.Path]::GetFullPath((Join-Path $ProjectDir $Name))
        if (Test-Path -LiteralPath $FullPath -PathType Leaf) {
            $Result[(Get-RelativePath $FullPath)] = (Get-FileHash -LiteralPath $FullPath -Algorithm SHA256).Hash
        }
    }
    return $Result
}

function Invoke-PromptSubmit($HookInput) {
    $State = Get-State $HookInput.session_id
    $State.Baseline = Get-DirtyAlFileHashes
    Save-State $HookInput.session_id $State
    exit 0
}

# Files changed this turn by any tool (e.g. a shell script), not only by Edit/Write.
# Changes that were already there when the user sent the prompt are the user's own work and are left alone.
function Get-ChangedThisTurn($State) {
    $Baseline = if ($State.Baseline) { $State.Baseline } else { @{} }
    $Current = Get-DirtyAlFileHashes
    return @($Current.Keys | Where-Object { $Baseline[$_] -ne $Current[$_] })
}

function Invoke-Stop($HookInput) {
    $State = Get-State $HookInput.session_id
    $Touched = @(@($State.Touched) + @(Get-ChangedThisTurn $State) | Where-Object { $_ } | Select-Object -Unique |
        Where-Object { Test-Path -LiteralPath (Join-Path $ProjectDir $_) })
    if ($Touched.Count -eq 0) { Remove-State $HookInput.session_id; exit 0 }

    $Config = Get-LintConfig
    $Problems = @($Touched | ForEach-Object { Get-RegexProblems $_ $Config -WholeFile }) + @(Get-CompilerProblems $Touched $Config)
    if ($Problems.Count -eq 0) { Remove-State $HookInput.session_id; exit 0 }

    $MadeProgress = $State.LastCount -and $Problems.Count -lt [int]$State.LastCount
    $State.Attempts = if ($MadeProgress) { 1 } else { [int]$State.Attempts + 1 }
    $State.LastCount = $Problems.Count
    if ($State.Attempts -gt $MaxStopAttempts) {
        Remove-State $HookInput.session_id
        @{ systemMessage = "AL lint: $($Problems.Count) problem(s) left in touched files after $MaxStopAttempts attempts without progress. Check the AL warnings in VS Code." } | ConvertTo-Json -Compress
        exit 0
    }
    Save-State $HookInput.session_id $State
    $Header = 'AL lint (Boy Scout Rule): files you touched are not clean yet (attempt {0} of {1}). Fix every finding below, including old code in those files. ' +
        'Tell the user if a finding is a false positive or the fix would be a breaking change:'
    Write-Problems ($Header -f $State.Attempts, $MaxStopAttempts) $Problems
    exit 2
}

if ($Path) {
    $Config = Get-LintConfig
    $Files = $Path | ForEach-Object { Get-ChildItem -LiteralPath $_ -Recurse -File -Filter *.al } | ForEach-Object { Get-RelativePath $_.FullName }
    $Problems = @($Files | ForEach-Object { Get-RegexProblems $_ $Config -All:$AllLines })
    $Problems
    if ($Problems.Count -gt 0) { exit 1 }
    exit 0
}

if (-not (Test-IsAlRepo)) { exit 0 }
if ($SessionStart) { Invoke-SessionStart }

[Console]::InputEncoding = [System.Text.Encoding]::UTF8
$HookInput = [Console]::In.ReadToEnd() | ConvertFrom-Json
if ($PromptSubmit) { Invoke-PromptSubmit $HookInput }
if ($Stop) { Invoke-Stop $HookInput }
Invoke-PostToolUse $HookInput
