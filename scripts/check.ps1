$errs = $null
$tokens = $null
$target = Join-Path $PSScriptRoot '..\CaptureBoost.ps1'
[void][System.Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$errs)
if ($errs -and $errs.Count -gt 0) {
    $errs | ForEach-Object { 'line ' + $_.Extent.StartLineNumber + ': ' + $_.Message }
    exit 1
}
'PARSE OK'
