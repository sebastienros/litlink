<#
.SYNOPSIS
Installs litlink on Windows (x64) from GitHub Releases, or updates it in place.

.DESCRIPTION
Downloads the Windows release archive (litlink-<version>-win-x64.zip), verifies its SHA-256 checksum
against SHA256SUMS.txt, extracts to <install dir>\<version>, links <install dir>\bin to the current
version via a directory junction, and adds <install dir>\bin to the user's PATH.

  irm https://github.com/sebastienros/litlink/releases/latest/download/install.ps1 | iex
  & ([scriptblock]::Create((irm https://github.com/sebastienros/litlink/releases/latest/download/install.ps1))) -Version 0.1.0

.PARAMETER Version
Install this version (e.g. 0.1.0 or v0.1.0; default: latest release).

.PARAMETER InstallDir
Where to install (default: $env:LITLINK_INSTALL_DIR, or %LOCALAPPDATA%\litlink).

.PARAMETER NoModifyPath
Do not add <install dir>\bin to the user's PATH.

.PARAMETER BaseUrl
Download archives and SHA256SUMS.txt from this URL instead of GitHub Releases.

.PARAMETER Uninstall
Remove litlink and what the installer added to the user's PATH.
#>
[CmdletBinding()]
param(
    [string] $Version,
    [string] $InstallDir,
    [switch] $NoModifyPath,
    [string] $BaseUrl,
    [switch] $Uninstall
)

$LitlinkRepo = 'sebastienros/litlink'

function Test-LitlinkWindows {
    return ($PSVersionTable.PSEdition -eq 'Desktop') -or ((Test-Path variable:IsWindows) -and $IsWindows)
}

function Get-LitlinkRid {
    if (-not (Test-LitlinkWindows)) {
        throw 'install.ps1 is for Windows: use install.sh on Linux and macOS'
    }
    $arch = $null
    try {
        $arch = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -ErrorAction Stop).PROCESSOR_ARCHITECTURE
    }
    catch {
        $arch = $env:PROCESSOR_ARCHITECTURE
    }
    switch ($arch) {
        'AMD64' { return 'win-x64' }
        default { throw "unsupported architecture $($arch): litlink ships prebuilt Windows binaries for x64 (win-x64)" }
    }
}

function Invoke-LitlinkDownload([string] $Uri, [string] $OutFile) {
    $attempt = 0
    while ($true) {
        try {
            Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing
            return
        }
        catch {
            $status = $null
            if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
                $status = [int] $_.Exception.Response.StatusCode
            }
            $attempt++
            if (($status -ge 400 -and $status -lt 500) -or $attempt -ge 3) { throw }
            Start-Sleep -Seconds $attempt
        }
    }
}

function Resolve-LitlinkLatestVersion([string] $Repo) {
    $latestUrl = "https://github.com/$Repo/releases/latest"
    $location = ''
    $req = [System.Net.HttpWebRequest]::Create($latestUrl)
    $req.AllowAutoRedirect = $false
    $req.UserAgent = 'litlink-installer'
    try {
        $resp = $req.GetResponse()
        try {
            $location = [string] $resp.Headers['Location']
            if (-not $location -and $resp.ResponseUri) {
                $location = $resp.ResponseUri.AbsoluteUri
            }
        }
        finally {
            $resp.Dispose()
        }
    }
    catch [System.Net.WebException] {
        if ($_.Exception.Response) {
            try {
                $location = [string] $_.Exception.Response.Headers['Location']
            }
            finally {
                $_.Exception.Response.Dispose()
            }
        }
        else {
            throw
        }
    }
    $tag = ''
    if ($location -match '/releases/tag/([^/?#]+)') {
        $tag = $Matches[1]
    }
    if ($tag.StartsWith('v')) { $tag = $tag.Substring(1) }
    if (-not $tag) {
        throw "cannot determine the latest litlink release from $latestUrl (pass -Version <version>)"
    }
    return $tag
}

function Get-LitlinkVersionFolders([string] $Root, [string] $Exe) {
    if (-not (Test-Path -LiteralPath $Root)) { return @() }
    return @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { -not $_.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -and (Test-Path -LiteralPath (Join-Path $_.FullName $Exe)) } |
        Select-Object -ExpandProperty Name)
}

function Set-LitlinkLink([string] $LinkPath, [string] $TargetPath) {
    if (Test-Path -LiteralPath $LinkPath) {
        $item = Get-Item -LiteralPath $LinkPath -Force
        if ($item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            [IO.Directory]::Delete($LinkPath)
        }
        else {
            Remove-Item -LiteralPath $LinkPath -Recurse -Force
        }
    }
    New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath | Out-Null
}

function Add-LitlinkPath([string] $BinDir) {
    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    if ($current) { $parts = $current.Split(';', [StringSplitOptions]::RemoveEmptyEntries) }
    if ($parts | Where-Object { $_.TrimEnd('\') -ieq $BinDir.TrimEnd('\') }) {
        return
    }
    if ($NoModifyPath) {
        Write-Host "Add $BinDir to your user PATH to run litlink."
        return
    }
    $updated = if ($current) { "$BinDir;$current" } else { $BinDir }
    [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    if (-not ($env:Path.Split(';') | Where-Object { $_.TrimEnd('\') -ieq $BinDir.TrimEnd('\') })) {
        $env:Path = "$BinDir;$env:Path"
    }
    Write-Host "Added $BinDir to your user PATH."
}

function Remove-LitlinkPath([string] $BinDir) {
    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $current) { return }
    $parts = $current.Split(';', [StringSplitOptions]::RemoveEmptyEntries)
    $filtered = @($parts | Where-Object { $_.TrimEnd('\') -ine $BinDir.TrimEnd('\') })
    if ($filtered.Count -ne $parts.Count) {
        [Environment]::SetEnvironmentVariable('Path', ($filtered -join ';'), 'User')
        Write-Host "Removed $BinDir from your user PATH."
    }
}

function Install-Litlink {
    $ErrorActionPreference = 'Stop'

    $root = if ($InstallDir) { $InstallDir } elseif ($env:LITLINK_INSTALL_DIR) { $env:LITLINK_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'litlink' }
    $root = [IO.Path]::GetFullPath($root)
    $bin = Join-Path $root 'bin'
    $executable = 'litlink.exe'

    if ($Uninstall) {
        if (Test-Path -LiteralPath $bin) {
            $item = Get-Item -LiteralPath $bin -Force
            if ($item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
                [IO.Directory]::Delete($bin)
            }
            else {
                Remove-Item -LiteralPath $bin -Recurse -Force
            }
        }
        foreach ($name in (Get-LitlinkVersionFolders $root $executable)) {
            Remove-Item -LiteralPath (Join-Path $root $name) -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ((Test-Path -LiteralPath $root) -and ((Get-ChildItem -LiteralPath $root -Force | Measure-Object).Count -eq 0)) {
            Remove-Item -LiteralPath $root -Force -ErrorAction SilentlyContinue
        }
        Remove-LitlinkPath $bin
        Write-Host "litlink was uninstalled from $root."
        return
    }

    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }

    $rid = Get-LitlinkRid

    if ($Version) {
        $foundVersion = if ($Version.StartsWith('v')) { $Version.Substring(1) } else { $Version }
    }
    else {
        if ($BaseUrl) { throw '-Version is required when -BaseUrl is set' }
        $foundVersion = Resolve-LitlinkLatestVersion $LitlinkRepo
    }

    if ($BaseUrl) {
        $downloadBase = $BaseUrl.TrimEnd('/')
    }
    else {
        $downloadBase = "https://github.com/$LitlinkRepo/releases/download/v$foundVersion"
    }

    $archiveName = "litlink-$foundVersion-$rid.zip"
    $target = Join-Path $root $foundVersion
    $installed = $false
    if (Test-Path -LiteralPath (Join-Path $target $executable)) {
        & (Join-Path $target $executable) --version *> $null
        $installed = $LASTEXITCODE -eq 0
    }

    if ($installed) {
        Write-Host "litlink $foundVersion ($rid) is already installed."
    }
    else {
        Write-Host "Downloading litlink $foundVersion ($rid)..."
        $temp = Join-Path ([IO.Path]::GetTempPath()) ("litlink-" + [Guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Path $temp | Out-Null
        try {
            $archivePath = Join-Path $temp $archiveName
            $sumsPath = Join-Path $temp 'SHA256SUMS.txt'
            Invoke-LitlinkDownload "$downloadBase/$archiveName" $archivePath
            Invoke-LitlinkDownload "$downloadBase/SHA256SUMS.txt" $sumsPath

            $expectedSha = $null
            foreach ($line in (Get-Content -LiteralPath $sumsPath)) {
                if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$') {
                    if ($Matches[2] -eq $archiveName) {
                        $expectedSha = $Matches[1].ToLowerInvariant()
                        break
                    }
                }
            }
            if (-not $expectedSha) {
                throw "no SHA-256 entry for $archiveName in SHA256SUMS.txt"
            }
            $actualSha = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actualSha -ne $expectedSha) {
                throw "SHA-256 mismatch for $($archiveName): expected $expectedSha, got $actualSha"
            }

            $extracted = Join-Path $temp 'extract'
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $extracted)

            $tool = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $executable -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $tool) {
                throw "archive $archiveName does not contain a $executable executable"
            }
            & $tool.FullName --version *> $null
            if ($LASTEXITCODE -ne 0) {
                throw "the downloaded litlink does not run ($($tool.FullName) --version failed)"
            }

            New-Item -ItemType Directory -Force -Path $root | Out-Null
            foreach ($path in @($target, "$target.tmp")) {
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
            }
            Copy-Item -LiteralPath $tool.Directory.FullName -Destination "$target.tmp" -Recurse
            Rename-Item -LiteralPath "$target.tmp" -NewName $foundVersion
        }
        finally {
            Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Set-LitlinkLink $bin $target
    $reported = & (Join-Path $bin $executable) --version
    Write-Host "$reported is installed in $target, linked from $bin."
    Add-LitlinkPath $bin
}

Install-Litlink
