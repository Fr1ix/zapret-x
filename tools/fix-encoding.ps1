# Utility: force UTF-8 BOM + CRLF for all .ps1 files and check syntax.
# ASCII-only on purpose: a Cyrillic script without BOM cannot even be parsed
# by PowerShell 5.1, so this one must never depend on the BOM.
$ErrorActionPreference = 'Stop'
$files = Get-ChildItem (Split-Path -Parent $PSScriptRoot) -Recurse -Filter *.ps1
foreach ($f in $files) {
    $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    $text = $text -replace [char]0xFEFF, ''
    $text = $text -replace "`r`n", "`n"
    $text = $text -replace "`n", "`r`n"
    [IO.File]::WriteAllText($f.FullName, $text, (New-Object Text.UTF8Encoding($true)))
}
$fail = 0
foreach ($f in $files) {
    $errs = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) {
        $fail++
        Write-Host ("FAIL {0}" -f $f.Name) -ForegroundColor Red
        $errs | Select-Object -First 5 | ForEach-Object {
            Write-Host ("   L{0}: {1}" -f $_.Extent.StartLineNumber, $_.Message) -ForegroundColor DarkRed
        }
    } else {
        Write-Host ("OK   {0}" -f $f.Name) -ForegroundColor Green
    }
}
Write-Host ("files with parse errors: {0}" -f $fail)
