param(
    [Parameter(Mandatory)]
    [ValidateSet('prepare', 'dependencies', 'activate', 'scene', 'world', 'return-license')]
    [string] $Phase
)

$ErrorActionPreference = 'Stop'
$schema = '3.10.7'
$logFolder = Join-Path $env:RUNNER_TEMP 'vrchat-logs'
$tools = Join-Path $env:RUNNER_TEMP 'vrchat-tools'
$runOutput = Join-Path $env:RUNNER_TEMP 'vrchat-output'
New-Item -ItemType Directory -Force -Path $logFolder, $tools, $runOutput | Out-Null

function Write-SafeLog([string] $Source, [string] $Name) {
    if (!(Test-Path -LiteralPath $Source -PathType Leaf)) { return }
    $lines = Get-Content -LiteralPath $Source | ForEach-Object {
        $line = $_
        foreach ($secretName in @('UNITY_SERIAL', 'UNITY_EMAIL', 'UNITY_PASSWORD',
                'VRCLI_USERNAME', 'VRCLI_PASSWORD', 'VRCLI_TOTP_SECRET')) {
            $value = [Environment]::GetEnvironmentVariable($secretName)
            if ($value) { $line = $line.Replace($value, '***') }
        }
        # SDK logs can contain signed file URLs.
        $line -replace 'https?://[^\s"''<>]+', '[URL removed]'
    }
    $lines | Set-Content (Join-Path $logFolder $Name) -Encoding utf8
    $lines | Select-Object -Last 45 | ForEach-Object { Write-Host $_ }
    Remove-Item -LiteralPath $Source -Force
}

function Invoke-Unity([string] $Name, [string[]] $UnityArguments) {
    $raw = Join-Path $env:RUNNER_TEMP "$Name.raw.log"
    $info = [System.Diagnostics.ProcessStartInfo]::new($env:UNITY_EDITOR_PATH)
    $info.UseShellExecute = $false
    foreach ($argument in ($UnityArguments + @('-logFile', $raw))) {
        $info.ArgumentList.Add($argument)
    }
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        if (!$process.WaitForExit(900000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "$Name timed out."
        }
        $exitCode = $process.ExitCode
    } finally {
        $process.Dispose()
        Write-SafeLog $raw "$Name.log"
    }
    if ($exitCode -ne 0) { throw "$Name failed (Unity exit $exitCode)." }
}

function Assert-Exit([string] $Command) {
    if ($LASTEXITCODE -ne 0) { throw "$Command failed (exit $LASTEXITCODE)." }
}

switch ($Phase) {
    'prepare' {
        if ($env:CI_PROJECT -eq 'smoke') {
            $project = Join-Path $env:GITHUB_WORKSPACE '.vrchat-ci-template'
            $scene = 'Assets/CiSmoke.unity'
            $blueprint = $env:CI_SMOKE_BLUEPRINT
        } else {
            if (!$env:CI_EXISTING_PROJECT -or !$env:CI_EXISTING_SCENE -or !$env:CI_EXISTING_BLUEPRINT) {
                throw 'Set VRCHAT_PROJECT_PATH, VRCHAT_SCENE_PATH, and VRCHAT_BLUEPRINT_ID in Actions variables.'
            }
            $project = [IO.Path]::GetFullPath((Join-Path $env:GITHUB_WORKSPACE $env:CI_EXISTING_PROJECT))
            $workspace = [IO.Path]::GetFullPath($env:GITHUB_WORKSPACE).TrimEnd('\')
            if ($project -ne $workspace -and !$project.StartsWith("$workspace\", [StringComparison]::OrdinalIgnoreCase)) {
                throw 'The project path must stay inside the repository.'
            }
            $scene = $env:CI_EXISTING_SCENE
            if ($scene -cnotmatch '^Assets/(?:[^/\\]+/)*[^/\\]+\.unity$' -or $scene -match '(?:^|/)\.\.?(/|$)' -or
                !(Test-Path -LiteralPath (Join-Path $project $scene) -PathType Leaf)) {
                throw 'VRCHAT_SCENE_PATH must point to a committed Assets/...unity scene.'
            }
            $blueprint = $env:CI_EXISTING_BLUEPRINT
            if ($env:CI_OPERATION -eq 'deploy-new') { throw 'New uploads are supported only for the smoke project.' }
        }
        if ($blueprint -and $blueprint -cnotmatch '^wrld_[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') {
            throw 'The configured Blueprint ID must be a wrld_ UUID.'
        }
        if ($env:CI_OPERATION -eq 'deploy-existing' -and !$blueprint) {
            throw 'Set the existing private world Blueprint ID before updating it.'
        }
        if ($env:CI_OPERATION -eq 'deploy-new' -and $blueprint) {
            throw 'This smoke project already has a Blueprint ID. Select deploy-existing.'
        }
        if ($env:CI_OPERATION.StartsWith('deploy-') -and $env:CI_CONSENT -ne 'true') {
            throw 'Confirm content ownership and the AI disclosure before uploading.'
        }
        $version = Join-Path $project 'ProjectSettings/ProjectVersion.txt'
        $projectVersion = Get-Content -LiteralPath $version -Raw
        if ($projectVersion -notmatch '(?m)^m_EditorVersion: 2022\.3\.22f1\s*$') {
            throw 'The current VRChat project must use Unity 2022.3.22f1.'
        }
        @("project=$project", "scene=$scene", "blueprint=$blueprint", "version-file=$version") |
            Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8
        @("CI_PROJECT_PATH=$project", "CI_SCENE=$scene", "CI_BLUEPRINT=$blueprint") |
            Add-Content -LiteralPath $env:GITHUB_ENV -Encoding utf8
    }
    'dependencies' {
        $vpm = Join-Path $tools 'vpm.exe'
        dotnet tool install vrchat.vpm.cli --version 0.1.28 --tool-path $tools
        Assert-Exit 'VPM CLI installation'
        $env:PATH = "$tools;$env:PATH"

        if ($env:CI_PROJECT -eq 'smoke') {
            $manifest = [ordered]@{ dependencies = [ordered]@{
                'com.vrchat.base' = @{ version = $schema }
                'com.vrchat.worlds' = @{ version = $schema }
            } }
            $manifest | ConvertTo-Json -Depth 4 |
                Set-Content -LiteralPath (Join-Path $env:CI_PROJECT_PATH 'Packages/vpm-manifest.json') -Encoding utf8
        }
        foreach ($repo in ($env:CI_VPM_REPOS -split '\r?\n')) {
            if (!$repo.Trim()) { continue }
            $uri = [Uri]::new($repo.Trim())
            if (!$uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.UserInfo) {
                throw 'Each VPM repository must be an HTTPS URL without embedded credentials.'
            }
            & $vpm add repo $uri.AbsoluteUri
            Assert-Exit 'VPM repository setup'
        }
        & $vpm resolve project $env:CI_PROJECT_PATH
        Assert-Exit 'VPM restore'
        foreach ($package in @('com.vrchat.base', 'com.vrchat.worlds')) {
            $version = (Get-Content -Raw -LiteralPath (Join-Path $env:CI_PROJECT_PATH "Packages/$package/package.json") |
                ConvertFrom-Json).version
            if ($version -ne $schema) { throw "$package must resolve to $schema. Found $version." }
        }

        $patch = Join-Path $env:GITHUB_WORKSPACE '.github/vrchat/vrcli.patch'
        git -C .vrchat-ci-vrcli apply --check $patch
        Assert-Exit 'VRCLI patch check'
        git -C .vrchat-ci-vrcli apply $patch
        Assert-Exit 'VRCLI patch'
        dotnet publish .vrchat-ci-vrcli/src/VRCLI/VRCLI.csproj -c Release -r win-x64 --no-self-contained -o (Join-Path $tools 'vrcli')
        Assert-Exit 'VRCLI compilation'

        $fingerprint = Get-FileHash -LiteralPath @(
            (Join-Path $env:CI_PROJECT_PATH 'Packages/vpm-manifest.json'),
            (Join-Path $env:CI_PROJECT_PATH 'Packages/manifest.json'),
            $patch,
            (Join-Path $env:GITHUB_WORKSPACE '.github/vrchat/SmokeWorld.cs')
        )
        $bytes = [Text.Encoding]::UTF8.GetBytes(($fingerprint.Hash -join ''))
        $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
        "key=$key" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8
    }
    'activate' {
        foreach ($name in @('UNITY_SERIAL', 'UNITY_EMAIL', 'UNITY_PASSWORD')) {
            if (![Environment]::GetEnvironmentVariable($name)) {
                throw "Missing Actions secret $name. Use an eligible Unity serial license for this hosted runner."
            }
        }
        # Mark the activation attempt so transport errors can still trigger a return.
        New-Item -ItemType File -Path (Join-Path $tools 'activation-attempted') -Force | Out-Null
        Invoke-Unity 'unity-activate' @('-batchmode', '-nographics', '-quit',
            '-serial', $env:UNITY_SERIAL, '-username', $env:UNITY_EMAIL, '-password', $env:UNITY_PASSWORD)
    }
    'scene' {
        $env:CI_SMOKE_THUMBNAIL = Join-Path $runOutput 'thumbnail.png'
        $editor = Join-Path $env:CI_PROJECT_PATH 'Assets/Editor'
        New-Item -ItemType Directory -Path $editor -Force | Out-Null
        Copy-Item -LiteralPath '.github/vrchat/SmokeWorld.cs' -Destination $editor
        $target = switch ($env:CI_PLATFORM) { 'StandaloneWindows64' { 'Win64' } default { $env:CI_PLATFORM } }
        $argsForScene = @('-batchmode', '-nographics', '-accept-apiupdate', '-projectPath', $env:CI_PROJECT_PATH,
            '-buildTarget', $target, '-executeMethod', 'CiSmokeWorld.Create')
        Invoke-Unity 'unity-smoke-scene' $argsForScene
        if (!(Test-Path -LiteralPath (Join-Path $env:CI_PROJECT_PATH $env:CI_SCENE) -PathType Leaf) -or
            !(Test-Path -LiteralPath $env:CI_SMOKE_THUMBNAIL -PathType Leaf)) {
            throw 'Unity did not produce the smoke scene and thumbnail.'
        }
    }
    'world' {
        foreach ($name in @('VRCLI_USERNAME', 'VRCLI_PASSWORD', 'VRCLI_TOTP_SECRET')) {
            if (![Environment]::GetEnvironmentVariable($name)) {
                throw "Missing Actions secret ${name}. Use VRChat app-based 2FA for unattended login."
            }
        }
        $env:PATH = "$tools;$env:PATH"
        $vrcli = Join-Path $tools 'vrcli/VRCLI.exe'
        $env:VRCHAT_CI_BUNDLE_DIR = ''
        $env:VRCHAT_CI_REQUIRE_SCENE_ID = if ($env:CI_PROJECT -eq 'existing') { '1' } else { '0' }
        if ($env:CI_OPERATION -eq 'build') {
            $env:VRCHAT_CI_BUNDLE_DIR = $runOutput
        }
        if ($env:CI_OPERATION.StartsWith('deploy-')) {
            if ($env:CI_PROJECT -eq 'smoke') {
                $env:VRCHAT_CI_AI_TAGS = 'ai_assets,ai_other'
                $env:VRCHAT_CI_AI_DETAILS = 'AI assisted the editor tool and CI testing that generated this test world and its thumbnail.'
            } else {
                $env:VRCHAT_CI_AI_TAGS = $env:CI_AI_TAGS
                $env:VRCHAT_CI_AI_DETAILS = $env:CI_AI_DETAILS
            }
        }

        # Use an explicit empty config so a project's interactive defaults cannot change the CI operation.
        $config = Join-Path $tools 'vrcli-ci.json'
        '{}' | Set-Content -LiteralPath $config -Encoding utf8
        $common = @('--config', $config, '--project', $env:CI_PROJECT_PATH, '--scene', $env:CI_SCENE,
            '--platform', $env:CI_PLATFORM, '--unity', $env:UNITY_EDITOR_PATH, '--skip-vpm-resolve', '--json', '--timeout', '2400')
        $selectedId = @()
        if ($env:CI_BLUEPRINT) { $selectedId = @('--blueprint', $env:CI_BLUEPRINT) }

        $operations = @('check')
        if ($env:CI_OPERATION -ne 'check') { $operations += 'deploy' }
        foreach ($operation in $operations) {
            $invocation = @($operation) + $common + $selectedId
            if ($operation -eq 'deploy') {
                $invocation += '--yes'
                if (!$env:CI_BLUEPRINT) {
                    $invocation += @('--new', '--title', 'MotionStudio CI Smoke',
                        '--thumbnail', (Join-Path $runOutput 'thumbnail.png'), '--capacity', '8', '--recommended-capacity', '8')
                }
            }
            $json = Join-Path $env:RUNNER_TEMP "vrcli-$operation.raw.json"
            $raw = Join-Path $env:RUNNER_TEMP "vrcli-$operation.raw.log"
            & $vrcli @invocation 1> $json 2> $raw
            $exitCode = $LASTEXITCODE
            try {
                $result = Get-Content -LiteralPath $json -Raw | ConvertFrom-Json
            } finally {
                Write-SafeLog $raw "vrcli-$operation.log"
                Write-SafeLog $json "vrcli-$operation.json"
            }
            if ($exitCode -ne 0 -or !$result.Success -or $result.ContentType -ne 'World') {
                throw "VRCLI $operation failed (exit $exitCode). See the VRChat diagnostics artifact."
            }
        }
        if ($env:CI_OPERATION -eq 'build' -and !(Test-Path -LiteralPath (Join-Path $runOutput 'world.vrcw') -PathType Leaf)) {
            throw 'The build completed without a VRChat bundle.'
        }
        if ($env:CI_OPERATION.StartsWith('deploy-')) {
            if (!$result.Verified -or $result.Blueprint -cnotmatch '^wrld_[0-9a-f-]{36}$' -or
                ($env:CI_BLUEPRINT -and $result.Blueprint -cne $env:CI_BLUEPRINT)) {
                throw 'VRCLI did not verify the expected world and platform on the VRChat server.'
            }
            "[Open private world](https://vrchat.com/home/world/$($result.Blueprint))" |
                Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
        }
        "VRCLI $($env:CI_OPERATION) passed for $($env:CI_PLATFORM)." |
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    }
    'return-license' {
        if (Test-Path -LiteralPath (Join-Path $tools 'activation-attempted')) {
            Invoke-Unity 'unity-return' @('-batchmode', '-nographics', '-quit', '-returnlicense')
        }
    }
}
