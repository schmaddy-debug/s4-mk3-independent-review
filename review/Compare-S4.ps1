# Run only in a disposable GitHub-hosted Windows job.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_EVENT_NAME -ne 'workflow_dispatch' -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_ARCH -ne 'X64' -or
    $env:RUNNER_OS -ne 'Windows') {
    throw 'Manual hosted Windows x64 job required.'
}

function Confirm-Digest($Path, $Expected, $Algorithm = 'SHA256') {
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash
    if ($actual -ne $Expected) { throw "Digest mismatch for $Path ($actual)" }
    Write-Host "$Algorithm $actual $Path"
}

function Receive-VerifiedFile($Url, $Path, $Expected, $Algorithm = 'SHA256') {
    Invoke-WebRequest -Uri $Url -OutFile $Path -MaximumRetryCount 2
    Confirm-Digest $Path $Expected $Algorithm
}

function Get-ZipInventory($Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    $hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($entry in $zip.Entries) {
            if (!$entry.Name) { continue }
            $name = $entry.FullName.Replace('\','/')
            if ($name -match '(^/|(^|/)\.\.(/|$)|[:\r\n])') { throw 'Unexpected archive path' }
            $stream = $entry.Open()
            try { $hashes.Add($name, (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash) }
            finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    return ,$hashes
}

$commit = 'd63770c0ae136d99d1a7a98571288ce86698f713'
$repo = 'jtoronto/S4MK3-HID-MIDI-BRIDGE'
$root = Join-Path $env:RUNNER_TEMP 's4-review'
New-Item -ItemType Directory -Path $root | Out-Null
Set-Location $root
$source = Join-Path $root "S4MK3-HID-MIDI-BRIDGE-$commit"
$app = Join-Path $source 'windows/bridge-app'
$publish = Join-Path $root 'portable'
$feed = Join-Path $root 'feed'
$env:NUGET_PACKAGES = Join-Path $root 'nuget'
$env:CARGO_HOME = Join-Path $root 'cargo'
$env:DOTNET_ROOT = Join-Path $root 'sdk'
$env:DOTNET_CLI_HOME = Join-Path $root 'dotnet-home'
New-Item -ItemType Directory -Path $feed | Out-Null

# Read the reference archive as data only. Never extract its binaries into the build tree.
Receive-VerifiedFile "https://github.com/$repo/releases/download/v0.6.0-beta.1/S4-MK3-Bridge-0.6.0-beta.1-win-x64.zip" 'published.zip' 'CFD16FBDDDAA4B8DD9BA4A5FAC0AD07728314D2BE57FA5E4A0F09134949B4F73'
$reference = Get-ZipInventory (Join-Path $root 'published.zip')
if ($reference.Count -ne 628) { throw "Expected 628 published files. Found $($reference.Count)." }
Receive-VerifiedFile "https://codeload.github.com/$repo/zip/$commit" 'source.zip' '7A2AEE630ED6DAD73FFC88656C7D802848F8D8DFF2C94C5D2296016BDAE21D19'
[IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $root 'source.zip'), $root)
Confirm-Digest "$source/Cargo.lock" 'D752FF8369C46CDF29F62E012F7B86797BCF89FE7972877BFBC00273D1A25A3A'
Confirm-Digest "$app/packages.lock.json" '9C37954DAEEFE463CCA061411FBBECEBFB40EA8B03823E6C76F1B6A078C3D603'

$midi = 'Windows.Devices.Midi2.0.99.92-preview.11.nupkg'
Receive-VerifiedFile "https://github.com/microsoft/MIDI/releases/download/inbox-preview-11/$midi" "$feed/$midi" '13AFC6E6DA2ADAC309AB8C174352F46F1C0EBE2D79E65475BD6274DEFB73DF74'
Receive-VerifiedFile 'https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.403/dotnet-sdk-10.0.403-win-x64.zip' 'sdk.zip' '7a114c318fa7f1d9822991b534b2814d0e78386ceda816b371f5141acefe741d87ccb606ede06cadac8f9ac5070e32b708a67bbd1619ff5e5a7858a27874ef48' 'SHA512'
[IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $root 'sdk.zip'), $env:DOTNET_ROOT)
$dotnet = Join-Path $env:DOTNET_ROOT 'dotnet.exe'
$env:PATH = "$env:DOTNET_ROOT;$env:PATH"
Set-Location $app
if ((& $dotnet --version) -ne '10.0.403') { throw 'SDK mismatch' }
$config = Join-Path $root 'NuGet.Config'
@"
<configuration>
  <packageSources>
    <clear />
    <add key="verified-midi" value="$feed" />
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
  </packageSources>
</configuration>
"@ | Set-Content -LiteralPath $config -Encoding utf8
& $dotnet restore S4Bridge.csproj --locked-mode --configfile $config -p:UseSharedCompilation=false
& $dotnet publish S4Bridge.csproj --no-restore -c Release -r win-x64 --self-contained true -p:PublishTrimmed=false -p:PublishSingleFile=false -p:UseSharedCompilation=false -o $publish
$symbols = Join-Path $publish 'Windows.Devices.Midi2.pdb'
if (Test-Path -LiteralPath $symbols) { Move-Item -LiteralPath $symbols -Destination $root }

Set-Location $source
# Use the hosted VS 2022 v143 toolset and Windows SDK. Record exact installed patch levels.
$locator = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$instances = & $locator -all -products '*' -prerelease -property installationPath
$vs = foreach ($instance in $instances) {
    Write-Host "Checking $instance"
    $tools = Get-ChildItem "$instance/VC/Tools/MSVC" -Directory -ErrorAction SilentlyContinue
    Write-Host "Toolsets $($tools.Name)"
    if ($tools.Name -like '14.44.*') { $instance; break }
}
if (!$vs) { throw 'MSVC 14.44 missing' }
Import-Module "$vs/Common7/Tools/Microsoft.VisualStudio.DevShell.dll"
Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64 -vcvars_ver=14.44 -winsdk=10.0.26100.0' | Out-Null
if ($env:VCToolsVersion -notlike '14.44.*' -or $env:WindowsSDKVersion.TrimEnd('\') -ne '10.0.26100.0') {
    throw 'Required MSVC 14.44 and SDK 10.0.26100.0 combination unavailable'
}
Write-Host "MSVC $env:VCToolsVersion Windows SDK $env:WindowsSDKVersion"
$target = 'x86_64-pc-windows-msvc'
$env:RUSTUP_TOOLCHAIN = "1.95.0-$target"
rustup toolchain install $env:RUSTUP_TOOLCHAIN --profile minimal --no-self-update
rustc -Vv
cargo -V
$env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = '-C target-feature=+crt-static'
cargo fetch --locked --target $target
cargo build --frozen --release --target $target --bin s4mk3-hid-midi-bridge
$engine = Join-Path $source "target/$target/release/s4mk3-hid-midi-bridge.exe"
$resources = Join-Path $publish 'Resources'
Copy-Item -LiteralPath $engine -Destination $resources
# Only the independently compiled engine is invoked in mapping-generation mode.
& $engine --midi-backend bloop --generate-mapping "$resources/S4 MK3 Bridge Windows.djayMidiMapping"
& $engine --midi-backend bloop --djay6-assignable --generate-mapping "$resources/S4 MK3 Bridge Windows djay 6.djayMidiMapping"
foreach ($required in 'S4Bridge.exe','S4Bridge.dll','Resources/s4mk3-hid-midi-bridge.exe','Resources/S4 MK3 Bridge Windows.djayMidiMapping','Resources/S4 MK3 Bridge Windows djay 6.djayMidiMapping') {
    if ((Get-Item -LiteralPath (Join-Path $publish $required)).Length -le 0) { throw "Empty output $required" }
}
$runtime = Join-Path $env:NUGET_PACKAGES 'microsoft.netcore.app.runtime.win-x64/10.0.14'
$notices = Join-Path $publish 'notices/dotnet-10.0.14'
New-Item -ItemType Directory -Path $notices -Force | Out-Null
foreach ($file in 'LICENSE.TXT','THIRD-PARTY-NOTICES.TXT') {
    Copy-Item -LiteralPath (Join-Path $runtime $file) -Destination $notices
}
$builtZip = Join-Path $root 'independent-win-x64.zip'
[IO.Compression.ZipFile]::CreateFromDirectory($publish, $builtZip)
$built = Get-ZipInventory $builtZip
Write-Host "Independent ZIP SHA256 $((Get-FileHash -LiteralPath $builtZip).Hash)"
$names = @($reference.Keys) + @($built.Keys) | Sort-Object -Unique
$rows = foreach ($name in $names) {
    $status = if (!$built.ContainsKey($name)) { 'missing' }
        elseif (!$reference.ContainsKey($name)) { 'extra' }
        elseif ($reference[$name] -eq $built[$name]) { 'match' }
        else { 'changed' }
    $category = if ($name -like 'notices/*') { 'notice' }
        elseif ($name -match '\.(exe|dll)$') { 'binary' }
        elseif ($name -like '*.djayMidiMapping') { 'mapping' }
        else { 'other' }
    [pscustomobject]@{Path=$name; Category=$category; Status=$status; PublishedSHA256=$reference[$name]; BuiltSHA256=$built[$name]}
}
$rows | Export-Csv -LiteralPath "$root/comparison.csv" -NoTypeInformation
Write-Host 'BEGIN S4 INVENTORY CSV'
Get-Content -LiteralPath "$root/comparison.csv" | ForEach-Object { Write-Host $_ }
Write-Host 'END S4 INVENTORY CSV'
$differences = @($rows | Where-Object Status -ne 'match')
$summary = @('## S4 MK3 independent comparison', "Source $commit", "Published $($reference.Count) files, built $($built.Count) files.", '')
$summary += $rows | Group-Object Status | ForEach-Object { "- $($_.Name) $($_.Count)" }
$summary += $differences | Group-Object Category,Status | ForEach-Object { "- $($_.Name) $($_.Count)" }
$summary += 'See the inventory CSV in the job log for both SHA-256 columns. No binaries retained.'
$summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY
if ($differences.Count) { throw "Review required for $($differences.Count) discrepancies. See inventory above." }
