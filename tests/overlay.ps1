$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$apply = Join-Path $repo 'scripts\apply-rstudio-jp-overlay.ps1'
$fixture = Join-Path $repo ('output\smoke ' + [guid]::NewGuid().ToString('N'))
$base = Join-Path $fixture 'base'
$target = Join-Path $fixture 'rstudio-jp-desktop'
$app = Join-Path $base 'resources\app'
$index = Join-Path $app 'www\index.htm'

function Assert-Rejected($Destination) {
    try { & $apply -BaseRoot $base -TargetRoot $Destination -Force | Out-Null }
    catch { return }
    throw "Unexpected success for $Destination"
}

try {
    New-Item -ItemType Directory -Path "$app\www" -Force | Out-Null
    New-Item -ItemType File -Path "$base\rstudio.exe" | Out-Null
    '1.2.3' | Set-Content "$app\VERSION"
    '{"productName":"RStudio","name":"rstudio","version":"1.2.3","description":""}' | Set-Content "$app\package.json"
    $title = [char]0x65E5
    $page = "<head><title>$title</title><link rel='stylesheet' href='css/icons.css'><script defer src=""js/js-yaml.min.js""></script></head>"
    [IO.File]::WriteAllText($index, $page)
    $result = & $apply -BaseRoot $base -TargetRoot $target
    $html = [IO.File]::ReadAllText("$target\resources\app\www\index.htm")
    if (!$result.OverlayApplied -or !$html.Contains($title) -or
        [regex]::Matches($html, 'jp-customize\.css').Count -ne 1 -or
        [regex]::Matches($html, 'jp-customize\.js').Count -ne 1) {
        throw 'The overlay must register both assets and preserve UTF-8 text'
    }
    $before = Get-FileHash "$target\resources\app\www\index.htm"
    [IO.File]::WriteAllText($index, '<html><head></head></html>')
    Assert-Rejected $target
    if ((Get-FileHash "$target\resources\app\www\index.htm").Hash -ne $before.Hash) {
        throw 'Failed update changed the previous installation'
    }
    [IO.File]::WriteAllText($index, $html)
    $oldDirectory = [Environment]::CurrentDirectory
    try {
        [Environment]::CurrentDirectory = $target
        $updated = & $apply -BaseRoot $base -TargetRoot $target -Force
        if ([Environment]::CurrentDirectory -ne $target) { throw 'Did not restore working directory' }
    } finally { [Environment]::CurrentDirectory = $oldDirectory }
    if (!(Test-Path -LiteralPath "$($updated.BackupRoot)\rstudio.exe")) { throw 'Missing previous app' }
    $html = [IO.File]::ReadAllText("$target\resources\app\www\index.htm")
    if ([regex]::Matches($html, 'jp-customize\.').Count -ne 2) { throw 'Duplicate assets' }
    Assert-Rejected $base
    Assert-Rejected (Join-Path $base 'nested')
    $unknown = Join-Path $fixture 'candidate-rstudio-jp-desktop'
    New-Item -ItemType Directory -Path $unknown | Out-Null
    Assert-Rejected $unknown

    & {
        $previous = $env:APPDATA
        $env:APPDATA = $fixture
        try {
            function Start-Process {
                param($FilePath, $WorkingDirectory, $ArgumentList)
                [pscustomobject]@{ Exe = $FilePath; Arguments = $ArgumentList }
            }
            $launch = & "$repo\scripts\start-rstudio-jp-desktop.ps1" -Workspace $fixture -AppRoot $target -SkipUpdate
            if ($launch.Exe -ne "$target\rstudio.exe" -or
                $launch.Arguments[0] -ne ('--user-data-dir="' + $fixture + '\rstudio-jp-state\electron"') -or
                $launch.Arguments[1] -ne ('--log-dir="' + $fixture + '\output\rstudio-jp-logs"')) {
                throw 'Launch paths must remain separate arguments even with spaces'
            }
        } finally { $env:APPDATA = $previous }
    }
    Write-Host 'Overlay smoke passed'
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
