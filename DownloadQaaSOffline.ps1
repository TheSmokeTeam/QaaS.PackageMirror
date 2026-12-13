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

$curl = Get-Command curl.exe -ErrorAction SilentlyContinue
$ProgressPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $false

$assets | ForEach-Object {
    $asset = $_
    $destination = Join-Path $folder $asset.name
    $temporaryFile = "$destination.$([Guid]::NewGuid().ToString('N')).part"
    $url = $asset.browser_download_url

    Write-Host "Downloading $($asset.name)"
    try {
        $usePowerShell = $true
        if ($curl) {
            & $curl --fail --location --retry 2 --output $temporaryFile -- $url
            $usePowerShell = $LASTEXITCODE -ne 0
            if ($usePowerShell) {
                Write-Warning "curl exited with code $LASTEXITCODE for $($asset.name). Trying PowerShell."
            }
        }

        if ($usePowerShell) {
            Invoke-WebRequest -Uri $url -OutFile $temporaryFile -UseBasicParsing
        }

        if ((Get-Item -LiteralPath $temporaryFile).Length -ne $asset.size) {
            throw "Downloaded size does not match the release metadata."
        }

        Move-Item -LiteralPath $temporaryFile -Destination $destination -Force
    }
    catch {
        throw "Download failed for $($asset.name). $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $temporaryFile) {
            Remove-Item -LiteralPath $temporaryFile -ErrorAction SilentlyContinue
        }
    }
}
