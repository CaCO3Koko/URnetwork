[CmdletBinding()]
param(
    [ValidateRange(1, 50)]
    [int]$Tries = 6,
    [string]$SourceRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Step([string]$Message) {
    Write-Host "[ur-cloud] $Message"
}

# The account JWTs and publisher config arrive as encrypted Actions secrets.
# They exist only as files in this per-job directory and are deleted in finally.
$accountsSecret = $env:UR_ACCOUNTS_GZIP_B64
$configSecret = $env:UR_PUBLISH_CONFIG_JSON
if ([string]::IsNullOrWhiteSpace($accountsSecret)) { throw "Missing Actions secret: UR_ACCOUNTS_GZIP_B64" }
if ([string]::IsNullOrWhiteSpace($configSecret)) { throw "Missing Actions secret: UR_PUBLISH_CONFIG_JSON" }

$tempRoot = if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { [IO.Path]::GetTempPath() } else { $env:RUNNER_TEMP }
$runtime = Join-Path $tempRoot ("ur-refresh-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $runtime -ErrorAction Stop | Out-Null
Write-Step "Ephemeral runtime: $runtime"

try {
    $filesToCopy = @("UrRefresh.exe", "residential.ps1", "publish.ps1")
    foreach ($name in $filesToCopy) {
        $src = Join-Path $SourceRoot $name
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Missing runtime file in repository: $name" }
        Copy-Item -LiteralPath $src -Destination (Join-Path $runtime $name) -Force
    }

    $accountsPath = Join-Path $runtime "accounts.json"
    $configPath = Join-Path $runtime "publish.config.json"

    # Decode the gzip-compressed account pool without logging the secret.
    $compressed = [Convert]::FromBase64String($accountsSecret.Trim())
    $ms = [IO.MemoryStream]::new($compressed, $false)
    $gz = [IO.Compression.GZipStream]::new($ms, [IO.Compression.CompressionMode]::Decompress)
    $fileStream = [IO.File]::Open($accountsPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $gz.CopyTo($fileStream)
    } finally {
        $fileStream.Dispose()
        $gz.Dispose()
        $ms.Dispose()
    }
    try {
        $accounts = Get-Content -LiteralPath $accountsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        throw "UR_ACCOUNTS_GZIP_B64 did not decode to valid accounts JSON."
    }
    $accountRows = @($accounts)
    $usableAccounts = @($accountRows | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.jwt) })
    if ($usableAccounts.Count -eq 0) { throw "Decoded account pool contains no usable JWT entries." }
    Write-Step "Decoded account payload: $($usableAccounts.Count) accounts with JWT (contents hidden)."

    [IO.File]::WriteAllText($configPath, $configSecret.Trim(), [Text.UTF8Encoding]::new($false))
    try {
        $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        throw "UR_PUBLISH_CONFIG_JSON is not valid JSON."
    }
    if ([string]::IsNullOrWhiteSpace([string]$cfg.backend) -or [string]::IsNullOrWhiteSpace([string]$cfg.subName) -or [string]::IsNullOrWhiteSpace([string]$cfg.file)) {
        throw "Publisher config must contain non-empty backend, subName, and file fields."
    }
    if (-not [Uri]::IsWellFormedUriString([string]$cfg.backend, [UriKind]::Absolute)) { throw "Publisher config backend is not an absolute URL." }
    $publishedFile = [IO.Path]::GetFileName([string]$cfg.file)
    if ($publishedFile -notin @("nodes-clash.yaml", "nodes-residential.yaml")) {
        throw "Publisher config file must be nodes-clash.yaml or nodes-residential.yaml."
    }
    Write-Step "Publisher config decoded (contents hidden); configured artifact: $publishedFile"

    $exePath = Join-Path $runtime "UrRefresh.exe"
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $exePath
    $psi.WorkingDirectory = $runtime
    $psi.UseShellExecute = $false
    # ArgumentList preserves the empty --proxy value, forcing direct URnetwork API access.
    # GitHub-hosted runners have no local mihomo listener; secrets never go into arguments.
    foreach ($argument in @('--accounts', $accountsPath, '--proxy', '', '--tries', [string]$Tries)) {
        [void]$psi.ArgumentList.Add($argument)
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $proc = [Diagnostics.Process]::Start($psi)
    if ($null -eq $proc) { throw "Failed to start UrRefresh.exe" }
    $proc.WaitForExit()
    $timer.Stop()
    $refresherExit = $proc.ExitCode
    $proc.Dispose()
    Write-Step ("Refresher exited with code {0} after {1:N1} seconds." -f $refresherExit, $timer.Elapsed.TotalSeconds)
    if ($refresherExit -ne 0) { throw "UrRefresh.exe failed with exit code $refresherExit" }

    $clashPath = Join-Path $runtime "nodes-clash.yaml"
    $txtPath = Join-Path $runtime "nodes.txt"
    $residentialPath = Join-Path $runtime "nodes-residential.yaml"
    if (-not (Test-Path -LiteralPath $clashPath -PathType Leaf)) { throw "Refresher produced no nodes-clash.yaml" }
    $alive = @(Get-Content -LiteralPath $clashPath -Encoding UTF8 | Where-Object { $_ -match "type: http" }).Count
    if ($alive -le 0) { throw "Refresher produced zero alive nodes; refusing to publish." }
    Write-Step "Alive deduplicated nodes: $alive"

    $residentialScript = Join-Path $runtime "residential.ps1"
    $resLines = @(& $residentialScript -Src $clashPath -Txt $txtPath -Out $residentialPath)
    foreach ($line in $resLines) { Write-Host ([string]$line) }
    $resText = [string]::Join([Environment]::NewLine, [string[]]$resLines)
    $resMatch = [regex]::Match($resText, "residential:\s*(\d+)\s*/\s*(\d+)")
    if (-not $resMatch.Success) { throw "residential.ps1 did not report node counts." }
    $resCount = [int]$resMatch.Groups[1].Value
    $resTotal = [int]$resMatch.Groups[2].Value
    if ($resTotal -ne $alive) { throw "Residential classifier inspected $resTotal nodes but refresher reported $alive alive nodes." }
    Write-Step "Residential-filtered nodes: $resCount / $resTotal"

    $publishedPath = Join-Path $runtime $publishedFile
    if (-not (Test-Path -LiteralPath $publishedPath -PathType Leaf)) { throw "Configured artifact was not generated: $publishedFile" }

    $publishScript = Join-Path $runtime "publish.ps1"
    $publishLines = @(& $publishScript)
    foreach ($line in $publishLines) { Write-Host ([string]$line) }
    $okLine = @($publishLines | Where-Object { ([string]$_).StartsWith("publish OK -> ") })
    if ($okLine.Count -ne 1) { throw "Publisher did not report publish OK." }

    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
        $summary = @(
            "## URnetwork refresh succeeded",
            "",
            "- Event: $($env:GITHUB_EVENT_NAME)",
            "- Alive deduplicated nodes: $alive",
            "- Residential-filtered nodes: $resCount / $resTotal",
            "- Published artifact: $publishedFile",
            "- Sub-Store PATCH and read-back SHA-256 verification passed",
            "- Completed (UTC): $([DateTime]::UtcNow.ToString("yyyy-MM-dd HH:mm:ss"))"
        )
        $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding UTF8
    }
    Write-Step "Cloud refresh completed successfully."
} finally {
    if (Test-Path -LiteralPath $runtime) { Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction SilentlyContinue }
}
