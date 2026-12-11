# pkg/pkg.ps1 — `ss pkg` package manager for ss modules, tools, and self-updates
$ErrorActionPreference = "Stop"

function Show-PkgHelp {
    Write-Host ""
    Write-Host "Usage:" -ForegroundColor Cyan
    Write-Host "  ss pkg <subcommand> [args...]"
    Write-Host ""
    Write-Host "Subcommands:" -ForegroundColor Cyan
    Write-Host "  install <name[:version]> [--yes|-y]   Install package into ~/.ss and run its install scripts"
    Write-Host "  list                                  List available and installed ss packages"
    Write-Host "  info <name[:version]>                 Show metadata and install scripts for a package"
    Write-Host "  remove <name> [--yes|-y]              Remove an installed package record from ~/.ss/pkg"
    Write-Host "  help                                  Show this help text"
    Write-Host ""
    Write-Host "Flags:" -ForegroundColor Cyan
    Write-Host "  --yes, -y                             Skip confirmation prompts before running install scripts"
    Write-Host ""
    Write-Host "Examples:" -ForegroundColor Cyan
    Write-Host "  ss pkg list"
    Write-Host "  ss pkg install ss"
    Write-Host "  ss pkg install ss:0.1.0 --yes"
}

function Confirm-ScriptExecution {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptRelPath,
        [Parameter(Mandatory = $true)][string]$ScriptFullPath,
        [switch]$AutoYes
    )

    if ($AutoYes) {
        Write-Host "    [--yes] Auto-approved script: $ScriptRelPath" -ForegroundColor DarkCyan
        return $true
    }

    Write-Host ""
    Write-Host "    Package requests to execute install script:" -ForegroundColor Yellow
    Write-Host "      Script : $ScriptRelPath" -ForegroundColor White
    Write-Host "      Path   : $ScriptFullPath" -ForegroundColor Gray

    while ($true) {
        $reply = Read-Host "    Execute this script? [y/N/v(iew)]"
        if ([string]::IsNullOrWhiteSpace($reply)) {
            return $false
        }
        switch ($reply.Trim().ToLowerInvariant()) {
            "y"    { return $true }
            "yes"  { return $true }
            "n"    { return $false }
            "no"   { return $false }
            "v"    {
                Write-Host "    --- Begin $ScriptRelPath ---" -ForegroundColor DarkGray
                Get-Content $ScriptFullPath | ForEach-Object { Write-Host "    | $_" -ForegroundColor Gray }
                Write-Host "    --- End $ScriptRelPath ---" -ForegroundColor DarkGray
            }
            "view" {
                Write-Host "    --- Begin $ScriptRelPath ---" -ForegroundColor DarkGray
                Get-Content $ScriptFullPath | ForEach-Object { Write-Host "    | $_" -ForegroundColor Gray }
                Write-Host "    --- End $ScriptRelPath ---" -ForegroundColor DarkGray
            }
            default {
                Write-Host "    Please enter 'y' (yes), 'n' (no), or 'v' (view script contents)." -ForegroundColor Gray
            }
        }
    }
}

$SsRoot       = Join-Path $HOME ".ss"
$InstalledDir = Join-Path $SsRoot "pkg\installed"
$LocalPkgsDir = Join-Path $PSScriptRoot "packages"
$GlobalPkgsDir = Join-Path $SsRoot "pkg\packages"

foreach ($d in @($SsRoot, $InstalledDir, $GlobalPkgsDir)) {
    if (-not (Test-Path $d)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }
}

# Sync repo-bundled pkg/packages into ~/.ss/pkg/packages so both local repo and ~/.ss stay current
if ((Test-Path $LocalPkgsDir -PathType Container) -and ($LocalPkgsDir -ne $GlobalPkgsDir)) {
    Copy-Item -Path "$LocalPkgsDir\*" -Destination $GlobalPkgsDir -Recurse -Force
}

$SubAction = $null
$Positional = [System.Collections.Generic.List[string]]::new()
$AutoYes   = $false
$Help      = $false

foreach ($rawArg in $args) {
    $a = [string]$rawArg
    if ($a -match '^(--|-)?(yes|y)$') {
        $AutoYes = $true
        continue
    }
    if ($a -match '^(--|-)?(help|h)$') {
        $Help = $true
        continue
    }
    if ($a.StartsWith("-")) {
        throw "Unknown flag '$a' for 'ss pkg'. Run 'ss pkg help' for valid options."
    }
    if (-not $SubAction) {
        $SubAction = $a.ToLowerInvariant()
    } else {
        $Positional.Add($a)
    }
}

if ($Help -or -not $SubAction -or $SubAction -eq "help") {
    Show-PkgHelp
    exit 0
}

function Resolve-SsToolPackage {
    param([string]$Spec)

    $parts   = $Spec.Split(":", 2)
    $PkgName = $parts[0].Trim()
    $ReqVer  = if ($parts.Count -gt 1 -and $parts[1].Trim() -ne "") { $parts[1].Trim() } else { $null }

    $PkgDir = Join-Path $GlobalPkgsDir $PkgName
    if (-not (Test-Path $PkgDir -PathType Container)) {
        throw "Package '$PkgName' not found in $GlobalPkgsDir"
    }

    $PkgJsonPath = Join-Path $PkgDir "package.json"
    if (-not (Test-Path $PkgJsonPath -PathType Leaf)) {
        throw "Missing package.json at $PkgJsonPath"
    }

    $Common = Get-Content $PkgJsonPath -Raw | ConvertFrom-Json
    $PkgVer = if ($ReqVer) {
        $ReqVer
    } elseif ($Common.default_version) {
        [string]$Common.default_version
    } else {
        throw "No version specified for '$PkgName' and no 'default_version' in $PkgJsonPath"
    }

    $VerJsonPath = Join-Path $PkgDir "$PkgVer.json"
    $Ver = if (Test-Path $VerJsonPath -PathType Leaf) {
        Get-Content $VerJsonPath -Raw | ConvertFrom-Json
    } else {
        [PSCustomObject]@{ version = $PkgVer }
    }

    return [PSCustomObject]@{
        Name           = if ($Common.name) { [string]$Common.name } else { $PkgName }
        Version        = $PkgVer
        DisplayVersion = if ($Ver.display_version) { [string]$Ver.display_version } else { "$PkgName $PkgVer" }
        Description    = [string]$Common.description
        Repo           = if ($Ver.repo) { [string]$Ver.repo } else { [string]$Common.repo }
        Branch         = if ($Ver.branch) { [string]$Ver.branch } elseif ($Common.branch) { [string]$Common.branch } else { "main" }
        Install        = if ($Ver.install) { $Ver.install } else { $Common.install }
        PackageDir     = $PkgDir
        PackageJson    = $PkgJsonPath
    }
}

switch ($SubAction) {
    "list" {
        Write-Host "[ss pkg] Available packages in ${GlobalPkgsDir}:" -ForegroundColor Cyan
        $dirs = Get-ChildItem -Path $GlobalPkgsDir -Directory -ErrorAction SilentlyContinue
        if (-not $dirs) {
            Write-Host "  (none)" -ForegroundColor Gray
            exit 0
        }
        foreach ($d in $dirs) {
            $pj = Join-Path $d.FullName "package.json"
            if (Test-Path $pj) {
                $meta = Get-Content $pj -Raw | ConvertFrom-Json
                $instFile = Join-Path $InstalledDir "$($d.Name).json"
                $status = if (Test-Path $instFile) {
                    $instMeta = Get-Content $instFile -Raw | ConvertFrom-Json
                    "[installed: $($instMeta.version)]"
                } else {
                    "[not installed]"
                }
                Write-Host ("  {0,-14} default={1,-8} {2,-22} - {3}" -f $d.Name, $meta.default_version, $status, $meta.description)
            }
        }
    }

    "info" {
        if ($Positional.Count -lt 1) {
            throw "Usage: ss pkg info <name[:version]>"
        }
        $Pkg = Resolve-SsToolPackage -Spec $Positional[0]
        Write-Host "[ss pkg] Package: $($Pkg.Name):$($Pkg.Version)" -ForegroundColor Cyan
        Write-Host "  Display Name : $($Pkg.DisplayVersion)"
        Write-Host "  Description  : $($Pkg.Description)"
        Write-Host "  Repository   : $($Pkg.Repo) (branch: $($Pkg.Branch))"
        Write-Host "  Manifest     : $($Pkg.PackageJson)"
        if ($Pkg.Install -and $Pkg.Install.scripts) {
            Write-Host "  Install Hooks:"
            foreach ($s in $Pkg.Install.scripts) {
                Write-Host "    - $s" -ForegroundColor Gray
            }
        }
    }

    "install" {
        if ($Positional.Count -lt 1) {
            throw "Usage: ss pkg install <name[:version]> [--yes|-y]"
        }
        $Pkg = Resolve-SsToolPackage -Spec $Positional[0]
        Write-Host "[ss pkg] ==> Installing $($Pkg.Name):$($Pkg.Version) ($($Pkg.DisplayVersion))" -ForegroundColor Cyan

        # Determine source root: if running inside matching repo checkout, copy directly; otherwise clone/fetch repo
        $RepoParent = Split-Path $PSScriptRoot -Parent
        $IsLocalSelfRepo = ($Pkg.Name -eq "ss") -and (Test-Path (Join-Path $RepoParent "ss.ps1"))
        $SourceRoot = $null

        if ($IsLocalSelfRepo) {
            $SourceRoot = $RepoParent
            Write-Host "    Source   : Local checkout ($SourceRoot)" -ForegroundColor Gray
        } elseif ($Pkg.Repo) {
            $CacheSrc = Join-Path $SsRoot "pkg\src\$($Pkg.Name)-$($Pkg.Version)"
            if (-not (Test-Path $CacheSrc)) {
                Write-Host "    Cloning $($Pkg.Repo) (branch: $($Pkg.Branch))..." -ForegroundColor Gray
                git -c core.askPass= clone --depth 1 --branch $Pkg.Branch $Pkg.Repo $CacheSrc
                if ($LASTEXITCODE -ne 0) { throw "git clone failed for $($Pkg.Repo)" }
            } else {
                Write-Host "    Updating cached source in $CacheSrc..." -ForegroundColor Gray
                git -c core.askPass= -C $CacheSrc fetch --depth 1 origin $Pkg.Branch
                if ($LASTEXITCODE -ne 0) { throw "git fetch failed for $($Pkg.Repo)" }
                git -C $CacheSrc checkout FETCH_HEAD
            }
            $SourceRoot = $CacheSrc
        } else {
            $SourceRoot = $Pkg.PackageDir
        }

        # Copy declared install artifacts into target_dir (defaults to ~/.ss)
        $TargetRoot = if ($Pkg.Install -and $Pkg.Install.target_dir) {
            $rawTarget = [string]$Pkg.Install.target_dir
            if ($rawTarget.StartsWith("~/") -or $rawTarget.StartsWith("~\")) {
                Join-Path $HOME $rawTarget.Substring(2)
            } elseif ($rawTarget -eq "~") {
                $HOME
            } else {
                $rawTarget
            }
        } else {
            $SsRoot
        }

        if (-not (Test-Path $TargetRoot)) {
            New-Item -ItemType Directory -Path $TargetRoot -Force | Out-Null
        }

        if ($Pkg.Install -and $Pkg.Install.copy) {
            foreach ($rule in $Pkg.Install.copy) {
                $src = Join-Path $SourceRoot ([string]$rule.from)
                $dst = Join-Path $TargetRoot ([string]$rule.to)
                if (-not (Test-Path $src)) {
                    throw "Install source item not found: $src"
                }
                $srcFull = (Resolve-Path $src).Path
                $dstFull = if (Test-Path $dst) { (Resolve-Path $dst).Path } else { $dst }
                if ($srcFull -eq $dstFull) {
                    Write-Host "    Skipped self-copy (already in place): $dstFull" -ForegroundColor Gray
                    continue
                }

                if ((Get-Item $src) -is [System.IO.DirectoryInfo]) {
                    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
                    Copy-Item -Path "$src\*" -Destination $dst -Recurse -Force
                } else {
                    New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
                    Copy-Item -Path $src -Destination $dst -Force
                }
                Write-Host "    Installed: $($rule.from) -> $dst" -ForegroundColor Gray
            }
        }

        # Execute each script listed in install.scripts after user confirmation (unless --yes / -y)
        $ExecutedScripts = [System.Collections.Generic.List[string]]::new()
        $SkippedScripts  = [System.Collections.Generic.List[string]]::new()

        if ($Pkg.Install -and $Pkg.Install.scripts) {
            foreach ($relScript in $Pkg.Install.scripts) {
                $rel = [string]$relScript
                # Look inside package directory first, then fall back to SourceRoot
                $candidatePkg = Join-Path $Pkg.PackageDir $rel
                $candidateSrc = Join-Path $SourceRoot $rel
                $scriptPath = if (Test-Path $candidatePkg -PathType Leaf) {
                    (Resolve-Path $candidatePkg).Path
                } elseif (Test-Path $candidateSrc -PathType Leaf) {
                    (Resolve-Path $candidateSrc).Path
                } else {
                    throw "Listed install script not found: $rel (checked $candidatePkg and $candidateSrc)"
                }

                $approved = Confirm-ScriptExecution -ScriptRelPath $rel -ScriptFullPath $scriptPath -AutoYes:$AutoYes
                if ($approved) {
                    Write-Host "    Running $rel ..." -ForegroundColor Cyan
                    & $scriptPath
                    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
                        throw "Install script '$rel' failed with exit code $LASTEXITCODE"
                    }
                    $ExecutedScripts.Add($rel)
                } else {
                    Write-Host "    Skipped $rel" -ForegroundColor DarkYellow
                    $SkippedScripts.Add($rel)
                }
            }
        }

        # Record installation receipt in ~/.ss/pkg/installed/<name>.json
        $Receipt = [ordered]@{
            name             = $Pkg.Name
            version          = $Pkg.Version
            display_version  = $Pkg.DisplayVersion
            target_dir       = $TargetRoot
            executed_scripts = $ExecutedScripts.ToArray()
            skipped_scripts  = $SkippedScripts.ToArray()
            installed_utc    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        }
        $Receipt | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $InstalledDir "$($Pkg.Name).json") -Encoding UTF8

        Write-Host "    [PASS] Installed $($Pkg.Name):$($Pkg.Version) ($($ExecutedScripts.Count) scripts ran, $($SkippedScripts.Count) skipped)" -ForegroundColor Green
    }

    "remove" {
        if ($Positional.Count -lt 1) {
            throw "Usage: ss pkg remove <name> [--yes|-y]"
        }
        $targetName = $Positional[0].Split(":")[0].Trim()
        $receiptPath = Join-Path $InstalledDir "$targetName.json"
        if (-not (Test-Path $receiptPath)) {
            throw "Package '$targetName' is not recorded as installed."
        }
        Remove-Item -Path $receiptPath -Force
        Write-Host "    [PASS] Removed install record for '$targetName'" -ForegroundColor Green
    }

    default {
        throw "Unknown 'ss pkg' subcommand '$SubAction'. Run 'ss pkg help' for valid commands."
    }
}
