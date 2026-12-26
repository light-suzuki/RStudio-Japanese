param(
    [Parameter(Mandatory = $true)]
    [string]$BaseRoot,

    [Parameter(Mandatory = $true)]
    [string]$TargetRoot,

    [string]$OverlaySourceRoot,

    [switch]$Force,
    [switch]$UpdateDesktopShortcut
)

$ErrorActionPreference = "Stop"

function Resolve-FullPath([string]$Path) {
    $executionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Test-IsChildPath([string]$Parent, [string]$Child) {
    $parentFull = [System.IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $childFull = [System.IO.Path]::GetFullPath($Child).TrimEnd('\') + '\'
    return $childFull.StartsWith($parentFull, [System.StringComparison]::OrdinalIgnoreCase)
}

function Assert-SafeTargetReplacement([string]$Path, [string]$WorkspaceRoot) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    $item = Get-Item -LiteralPath $Path
    if (-not $item.PSIsContainer) {
        throw "TargetRoot exists but is not a directory: $Path"
    }
    if (-not (Test-IsChildPath $WorkspaceRoot $Path) -or (Test-IsChildPath $Path $WorkspaceRoot)) {
        throw "TargetRoot must be strictly inside this repository workspace: $Path"
    }

    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        !(Test-Path -LiteralPath (Join-Path $Path "jp-overlay-manifest.json") -PathType Leaf) -or
        !(Test-Path -LiteralPath (Join-Path $Path "rstudio.exe") -PathType Leaf)) {
        throw "Refusing to replace a link or an unrecognized installation: $Path"
    }
}

function Copy-RequiredFile([string]$Source, [string]$Destination) {
    if (-not (Test-Path -LiteralPath $Source)) {
        throw "Required overlay file was not found: $Source"
    }
    $parent = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
}

function Copy-OptionalFile([string]$Source, [string]$Destination) {
    if (-not (Test-Path -LiteralPath $Source)) {
        return $false
    }
    $parent = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    return $true
}

function Get-JpIndexHtml([string]$IndexPath) {
    if (-not (Test-Path -LiteralPath $IndexPath)) {
        throw "RStudio index.htm was not found: $IndexPath"
    }
    $html = [IO.File]::ReadAllText($IndexPath)
    $css = '<link\b[^>]*\bhref\s*=\s*["'']jp-customize\.css["''][^>]*>'
    $js = '<script\b[^>]*\bsrc\s*=\s*["'']jp-customize\.js["''][^>]*>'
    if ($html -notmatch $css) {
        $html = $html -replace '(<link\b[^>]*\bhref\s*=\s*["'']css/icons\.css["''][^>]*>)', '$1<link rel="stylesheet" href="jp-customize.css" />'
    }
    if ($html -notmatch $js) {
        $html = $html -replace '(<script\b[^>]*\bsrc\s*=\s*["'']js/js-yaml\.min\.js["''][^>]*>)', '<script src="jp-customize.js"></script>$1'
    }
    $active = $html -replace '(?s)<!--.*?-->', ''
    if ([regex]::Matches($active, $css, 'IgnoreCase').Count -ne 1 -or
        [regex]::Matches($active, $js, 'IgnoreCase').Count -ne 1) {
        throw "Cannot register the overlay exactly once. Check the upstream index.htm layout."
    }
    return $html
}

function Update-PackageMetadata([string]$PackagePath) {
    $package = [IO.File]::ReadAllText($PackagePath) | ConvertFrom-Json
    $versionPath = Join-Path (Split-Path -Parent $PackagePath) "VERSION"
    $version = if (Test-Path -LiteralPath $versionPath) {
        (Get-Content -LiteralPath $versionPath -TotalCount 1).Trim()
    } else {
        $package.version
    }

    $package.name = "rstudio-jp-desktop"
    $package.productName = "Japanese Overlay for RStudio Desktop"
    $package.version = $version
    $package.description = "Unofficial local Japanese overlay for RStudio Desktop"
    [IO.File]::WriteAllText($PackagePath, ($package | ConvertTo-Json -Depth 20))
}

$scriptRoot = Split-Path -Parent $PSCommandPath
$workspace = Split-Path -Parent $scriptRoot
if (-not $OverlaySourceRoot) {
    $OverlaySourceRoot = Join-Path $workspace "overlays\rstudio-jp"
}

$base = Resolve-FullPath $BaseRoot
$target = (Resolve-FullPath $TargetRoot).TrimEnd('\')
$overlay = Resolve-FullPath $OverlaySourceRoot

if (-not (Test-Path -LiteralPath (Join-Path $base "resources\app\package.json"))) {
    throw "BaseRoot does not look like an unpacked RStudio xcopy folder: $base"
}
if (-not (Test-Path -LiteralPath (Join-Path $base "rstudio.exe"))) {
    throw "BaseRoot is missing rstudio.exe: $base"
}
if (-not (Test-Path -LiteralPath (Join-Path $overlay "jp-overlay-manifest.json"))) {
    throw "OverlaySourceRoot does not look like the JP overlay folder: $overlay"
}
foreach ($source in @($base, $overlay)) {
    if ((Test-IsChildPath $source $target) -or (Test-IsChildPath $target $source)) {
        throw "TargetRoot must not overlap BaseRoot or OverlaySourceRoot."
    }
}
if ((Test-Path -LiteralPath $target) -and -not $Force) {
    throw "TargetRoot already exists. Re-run with -Force after checking the path: $target"
}

$indexHtml = Get-JpIndexHtml (Join-Path $base "resources\app\www\index.htm")
Assert-SafeTargetReplacement $target $workspace
$destination = $target
$previousDirectory = $null
$target = $destination + ".staging-" + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $target | Out-Null
try {
    robocopy $base $target /E /XJ /COPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -gt 7) {
        throw "robocopy failed with exit code $LASTEXITCODE"
    }
    $global:LASTEXITCODE = 0

    Copy-RequiredFile (Join-Path $overlay "resources\app\www\jp-customize.css") (Join-Path $target "resources\app\www\jp-customize.css")
    Copy-RequiredFile (Join-Path $overlay "resources\app\www\jp-customize.js") (Join-Path $target "resources\app\www\jp-customize.js")
    $sessionOverlay = Join-Path $overlay "resources\app\bin\rsession-jp-utf8.exe"
    if (Test-Path -LiteralPath $sessionOverlay) {
        Copy-Item -LiteralPath (Join-Path $target "resources\app\bin\rsession-utf8.exe") -Destination (Join-Path $target "resources\app\bin\rsession-utf8-upstream.exe") -Force
        Copy-RequiredFile $sessionOverlay (Join-Path $target "resources\app\bin\rsession-utf8.exe")
        Copy-RequiredFile $sessionOverlay (Join-Path $target "resources\app\bin\rsession-jp-utf8.exe")
    }
    Copy-OptionalFile (Join-Path $overlay "resources\app\jp-assets\rstudio-jp.ico") (Join-Path $target "resources\app\jp-assets\rstudio-jp.ico") | Out-Null
    Copy-OptionalFile (Join-Path $overlay "resources\app\jp-assets\rstudio-jp.png") (Join-Path $target "resources\app\jp-assets\rstudio-jp.png") | Out-Null
    Copy-RequiredFile (Join-Path $overlay "jp-overlay-manifest.json") (Join-Path $target "jp-overlay-manifest.json")

    [IO.File]::WriteAllText((Join-Path $target "resources\app\www\index.htm"), $indexHtml)
    Update-PackageMetadata (Join-Path $target "resources\app\package.json")
    $version = (Get-Content -LiteralPath (Join-Path $target "resources\app\VERSION") -TotalCount 1).Trim()
    $backup = $null
    if (Test-Path -LiteralPath $destination) {
        if (-not $Force) { throw "TargetRoot appeared while building: $destination" }
        Assert-SafeTargetReplacement $destination $workspace
        $backup = $destination + "-backup-" + [guid]::NewGuid().ToString('N')
        # Older desktop shortcuts start PowerShell inside the directory to replace.
        $previousDirectory = [Environment]::CurrentDirectory
        if (Test-IsChildPath $destination $previousDirectory) {
            [Environment]::CurrentDirectory = $workspace
        }
        [IO.Directory]::Move($destination, $backup)
    }
    try {
        [IO.Directory]::Move($target, $destination)
    } catch {
        if ($backup -and !(Test-Path -LiteralPath $destination)) {
            [IO.Directory]::Move($backup, $destination)
        }
        throw
    }
} finally {
    if ($previousDirectory -and (Test-Path -LiteralPath $previousDirectory -PathType Container)) {
        [Environment]::CurrentDirectory = $previousDirectory
    }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
}
$target = $destination
if ($UpdateDesktopShortcut) {
    $shortcutPath = Join-Path ([Environment]::GetFolderPath("Desktop")) "Japanese Overlay for RStudio Desktop.lnk"
    $scriptPath = Join-Path $workspace "scripts\start-rstudio-jp-desktop.ps1"
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $shortcut.Arguments = "-ExecutionPolicy Bypass -File `"$scriptPath`" -AppRoot `"$target`""
    $shortcut.WorkingDirectory = $workspace
    $iconPath = Join-Path $target "resources\app\jp-assets\rstudio-jp.ico"
    if (Test-Path -LiteralPath $iconPath) {
        $shortcut.IconLocation = $iconPath + ",0"
    }
    $shortcut.Description = "Unofficial local Japanese overlay for RStudio Desktop"
    $shortcut.Save()
}

[pscustomobject]@{
    BaseRoot = $base
    TargetRoot = $target
    Version = $version
    BackupRoot = $backup
    Exe = Join-Path $target "rstudio.exe"
    OverlayApplied = $true
}
