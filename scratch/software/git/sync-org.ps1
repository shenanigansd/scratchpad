param([Parameter(Mandatory)][string]$Org)

# One repo failing must not stop the rest, whatever the caller's settings are.
$ErrorActionPreference = 'Continue'
$PSNativeCommandUseErrorActionPreference = $false

$root = Join-Path $PSScriptRoot $Org
New-Item -ItemType Directory -Force -Path $root | Out-Null

$json = gh repo list $Org --limit 1000 --no-archived --json 'name,url,sshUrl,defaultBranchRef'
if ($LASTEXITCODE) { throw "gh repo list failed for $Org" }
$repos = $json | ConvertFrom-Json
$useSsh = (gh config get git_protocol --host github.com) -eq 'ssh'

$failed = @()
$skipped = @()

foreach ($repo in $repos) {
    $name = $repo.name
    $main = $repo.defaultBranchRef.name
    $path = Join-Path $root $name

    if (-not (Test-Path (Join-Path $path '.git'))) {
        Write-Host "Cloning $name"
        # Not `gh repo clone`: for a fork, it also fetches the parent repo.
        $url = if ($useSsh) { $repo.sshUrl } else { "$($repo.url).git" }
        git clone $url $path
        if ($LASTEXITCODE) { $failed += "$name (clone)" }
        continue
    }

    Write-Host "Updating $name"
    git -C $path fetch --prune origin
    if ($LASTEXITCODE) { $failed += "$name (fetch)"; continue }

    if (-not $main) { continue } # empty repo

    $branch = git -C $path branch --show-current
    if ($branch -ne $main) {
        $where = if ($branch) { "on $branch" } else { 'no branch checked out' }
        $skipped += "$name ($where)"
        continue
    }
    if (git -C $path status --porcelain --untracked-files=no) {
        $skipped += "$name (uncommitted changes)"
        continue
    }

    git -C $path merge --ff-only "origin/$main"
    if ($LASTEXITCODE) { $skipped += "$name (can't fast-forward $main)" }
}

# A pull updates an editable tool's code, but not its dependencies or commands.
$editable = 'editable = .*[\\/]' + [regex]::Escape($Org) + '[\\/]'
foreach ($receipt in Get-ChildItem (Join-Path (uv tool dir) '*/uv-receipt.toml')) {
    if (-not (Select-String -Path $receipt -Pattern $editable -Quiet)) { continue }
    $tool = $receipt.Directory.Name
    Write-Host "Upgrading $tool"
    uv tool upgrade $tool
    if ($LASTEXITCODE) { $failed += "$tool (upgrade)" }
}

if ($skipped) { Write-Warning "Fetched, but not pulled:`n  $($skipped -join "`n  ")" }
if ($failed) { Write-Warning "Failed:`n  $($failed -join "`n  ")" }
