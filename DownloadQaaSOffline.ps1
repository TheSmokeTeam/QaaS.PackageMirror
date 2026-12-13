[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$Tag
)

$ErrorActionPreference = 'Stop'
$api = 'https://api.github.com/repos/TheSmokeTeam/QaaS.PackageMirror/releases'
$endpoint = "$api/latest"
if ($PSBoundParameters.ContainsKey('Tag')) {
    $endpoint = "$api/tags/$([Uri]::EscapeDataString($Tag))"
}

$release = Invoke-RestMethod -Uri $endpoint
$assets = @($release.assets | Where-Object { $_.name -match '\.(zip|zim)$' })
if ($assets.Count -eq 0) {
    throw "Release '$($release.tag_name)' has no attached ZIP or ZIM files."
}

$folder = Join-Path 'qaas-mirror' $release.tag_name
New-Item -ItemType Directory -Path $folder -Force | Out-Null
Write-Host "Downloading $($assets.Count) files from $($release.tag_name) to $folder"

$urls = @($assets.browser_download_url)
Push-Location -LiteralPath $folder
try {
    curl.exe --fail-early --fail --location --retry 3 --retry-all-errors --remote-name-all @urls
    if ($LASTEXITCODE -ne 0) {
        throw "Download failed (curl exit code $LASTEXITCODE)."
    }
}
finally {
    Pop-Location
}
