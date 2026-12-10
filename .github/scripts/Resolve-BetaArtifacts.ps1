param([Parameter(Mandatory)][string] $OutputRoot)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Get-Api($Path) {
    gh api $Path | ConvertFrom-Json
}

function Get-TagBuild($Repository, $Tag, $RunId, $Workflow) {
    if ($Tag -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+-beta\.[1-9][0-9]*$' -or $RunId -cnotmatch '^[1-9][0-9]*$') {
        throw "Expected an exact beta tag and numeric workflow run ID for $Repository."
    }
    $ref = Get-Api "repos/$Repository/git/ref/tags/$Tag"
    if ($ref.ref -cne "refs/tags/$Tag") { throw "Unexpected tag ref for $Repository." }
    $object = $ref.object
    while ($object.type -eq 'tag') {
        $object = (Get-Api "repos/$Repository/git/tags/$($object.sha)").object
    }
    $run = Get-Api "repos/$Repository/actions/runs/$RunId"
    if ($object.type -cne 'commit' -or $run.head_sha -cne $object.sha -or
        $run.head_branch -cne $Tag -or "$($run.id)" -cne $RunId -or
        $run.repository.full_name -ine $Repository -or $run.head_repository.full_name -ine $Repository -or
        $run.path -cne ".github/workflows/$Workflow.yml" -or $run.event -cne 'push' -or
        $run.status -cne 'completed' -or $run.conclusion -cne 'success') {
        throw "Run $RunId must be the successful $Workflow tag-push build for $Repository@$Tag ($($object.sha))."
    }
    [ordered]@{ repository=$Repository; tag=$Tag; commit=$object.sha; runId=$RunId }
}

function Get-Artifact($Pin, $Name, $Destination) {
    $items = (Get-Api "repos/$($Pin.repository)/actions/runs/$($Pin.runId)/artifacts?per_page=100").artifacts
    $selected = @($items | Where-Object { $_.name -ceq $Name -and !$_.expired })
    if ($selected.Count -ne 1) { throw "Expected one live $Name artifact in run $($Pin.runId)." }
    gh run download $Pin.runId --repo $Pin.repository --name $Name --dir $Destination | Out-Host
    [ordered]@{ id=$selected[0].id; name=$Name; digest=$selected[0].digest }
}

function Read-Package($File) {
    $zip = [IO.Compression.ZipFile]::OpenRead($File)
    try {
        $spec = @($zip.Entries | Where-Object FullName -cmatch '^[^/\\]+\.nuspec$')
        if ($spec.Count -ne 1) { throw "Expected one root nuspec in $File." }
        $xml = [Xml.XmlDocument]::new()
        $xml.XmlResolver = $null
        $xml.Load($spec[0].Open())
        $xml.package.metadata
    } finally { $zip.Dispose() }
}

if (Test-Path -LiteralPath $OutputRoot) { throw "The beta staging directory must be new." }
$null = New-Item -ItemType Directory -Path $OutputRoot
$sources = @()
foreach ($item in @(
    @{ repo='QaaS.Framework'; tag=$env:FRAMEWORK_BETA_TAG; run=$env:FRAMEWORK_RUN_ID },
    @{ repo='QaaS.Runner'; tag=$env:RUNNER_BETA_TAG; run=$env:RUNNER_RUN_ID }
)) {
    $pin = Get-TagBuild "TheSmokeTeam/$($item.repo)" $item.tag $item.run 'ci'
    $dir = Join-Path $OutputRoot $item.repo
    $packed = Join-Path $OutputRoot "$($item.repo)-published"
    $pin.artifacts = @((Get-Artifact $pin 'restored-packages' $dir), (Get-Artifact $pin 'nuget-packages' $packed))
    $metadata = Get-Content -Raw -LiteralPath (Join-Path $dir 'restore-artifact-metadata.json') | ConvertFrom-Json
    if ($metadata.repository -ine $pin.repository -or $metadata.tag -cne $pin.tag -or "$($metadata.runId)" -cne $pin.runId) {
        throw "Restored package metadata differs from the selected run for $($pin.repository)."
    }
    $pin.packages = [ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $packed -Filter '*.nupkg' -File) {
        $spec = Read-Package $file.FullName
        $id = ([string]$spec.id).ToLowerInvariant()
        if ($id -cnotmatch '^qaas\.[a-z0-9.]+$' -or $spec.version -cne $pin.tag -or $spec.repository.commit -cne $pin.commit) {
            throw "Published nuspec identity/version/commit mismatch in $($file.Name)."
        }
        $restored = @(Get-ChildItem -LiteralPath (Join-Path $dir "$id/$($pin.tag)") -Filter '*.nupkg' -File)
        $digest = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($restored.Count -ne 1 -or (Get-FileHash -LiteralPath $restored[0].FullName).Hash -ine $digest) {
            throw "The restored copy of $id differs from the producer's published package."
        }
        $pin.packages.Add($id,$digest)
    }
    $sources += $pin
}
$runnerFramework = Read-Package (Get-ChildItem -LiteralPath (Join-Path $OutputRoot "QaaS.Runner/qaas.framework.executions/$env:FRAMEWORK_BETA_TAG") -Filter '*.nupkg' -File).FullName
if ($runnerFramework.version -cne $sources[0].tag -or $runnerFramework.repository.commit -cne $sources[0].commit) {
    throw 'Runner did not restore the selected Framework beta.'
}

$docs = $null
if ($env:DOCS_BETA_TAG -or $env:DOCS_RUN_ID) {
    $docs = Get-TagBuild 'TheSmokeTeam/qaas-docs' $env:DOCS_BETA_TAG $env:DOCS_RUN_ID 'docs'
    $dir = Join-Path $OutputRoot 'docs'
    $docs.artifact = Get-Artifact $docs 'qaas-docs-zim' $dir
    $release = Get-Api "repos/$($docs.repository)/releases/tags/$($docs.tag)"
    if ($release.draft -or !$release.prerelease -or $release.tag_name -cne $docs.tag) { throw 'Expected the tagged docs prerelease.' }
    $docs.assets = [ordered]@{}
    foreach ($name in @('qaas-docs.zim','qaas-docs-image.tgz','qaas-docs-zim-provenance.json')) {
        $asset = @($release.assets | Where-Object name -ceq $name)
        $digest = 'sha256:' + (Get-FileHash -LiteralPath (Join-Path $dir $name)).Hash.ToLowerInvariant()
        if ($asset.Count -ne 1 -or $asset[0].digest -cne $digest) {
            throw "Local $name does not match the tagged docs release asset."
        }
        $docs.assets.Add($name,$digest)
    }
}
[ordered]@{sources=$sources; docs=$docs} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutputRoot 'mirror-beta-provenance.json') -Encoding utf8NoBOM
