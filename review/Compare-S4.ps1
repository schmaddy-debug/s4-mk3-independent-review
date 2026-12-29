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
$env:RUSTUP_TOOLCHAIN = "1.88.0-$target"
rustup toolchain install $env:RUSTUP_TOOLCHAIN --profile minimal --no-self-update
rustc -Vv
cargo -V
$env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = '-C target-feature=+crt-static'
cargo fetch --locked --target $target
$lld=(Get-Command lld-link.exe -ErrorAction SilentlyContinue).Source
if($lld){ & $lld --version; $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER=$lld }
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

Set-Location $root
New-Item -ItemType Directory inspect | Out-Null
Set-Location inspect
'<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework><OutputType>Exe</OutputType></PropertyGroup></Project>' | Set-Content Inspect.csproj
@'
using System;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Collections.Generic;
using var zip=ZipFile.OpenRead("../published.zip");
byte[] Read(string name){using var s=zip.GetEntry(name).Open();using var m=new MemoryStream();s.CopyTo(m);return m.ToArray();}
string Hash(byte[] b)=>Convert.ToHexString(SHA256.HashData(b));
foreach(var name in new[]{"S4Bridge.dll","S4Bridge.exe","Resources/s4mk3-hid-midi-bridge.exe"}){
 var a=Read(name);var b=File.ReadAllBytes("../portable/"+name);
 using var x=new PEReader(new MemoryStream(a));using var y=new PEReader(new MemoryStream(b));
 Console.WriteLine($"CHECK {name} bytes {a.Length}/{b.Length} machine {x.PEHeaders.CoffHeader.Machine}/{y.PEHeaders.CoffHeader.Machine}");
 foreach(var sec in x.PEHeaders.SectionHeaders){var other=y.PEHeaders.SectionHeaders.FirstOrDefault(s=>s.Name==sec.Name);Console.WriteLine($"CHECK {name} {sec.Name} equal={other.SizeOfRawData==sec.SizeOfRawData && a.AsSpan(sec.PointerToRawData,sec.SizeOfRawData).SequenceEqual(b.AsSpan(other.PointerToRawData,other.SizeOfRawData))}");}
 if(name=="S4Bridge.exe"){foreach(var p in new[]{a,b}){var off=BitConverter.ToInt32(p,60);Array.Clear(p,off+8,4);Array.Clear(p,off+88,4);}Console.WriteLine("CHECK apphost ignoring PE timestamp/checksum="+a.SequenceEqual(b));}
 if(name!="S4Bridge.dll")continue;
 Dictionary<string,string> Scan(PEReader pe){var md=pe.GetMetadataReader();var map=new Dictionary<string,string>();int n=0;
 foreach(var h in md.MethodDefinitions){var m=md.GetMethodDefinition(h);var t=md.GetTypeDefinition(m.GetDeclaringType());string key=$"{++n}:{md.GetString(t.Namespace)}.{md.GetString(t.Name)}.{md.GetString(m.Name)}";var v=Hash(md.GetBlobBytes(m.Signature))+m.Attributes+m.ImplAttributes;
 if(m.RelativeVirtualAddress!=0){var body=pe.GetMethodBody(m.RelativeVirtualAddress);v+=Hash(pe.GetSectionData(m.RelativeVirtualAddress).GetContent(0,body.Size).ToArray());}map[key]=v;}return map;}
 var l=Scan(x);var r=Scan(y);var diff=l.Keys.Union(r.Keys).Where(k=>!l.ContainsKey(k)||!r.ContainsKey(k)||l[k]!=r[k]).ToList();Console.WriteLine($"CHECK methods {l.Count}/{r.Count} differing keys/bodies={diff.Count} sample={string.Join(",",diff.Take(6))}");
 byte[] Res(PEReader p){var d=p.PEHeaders.CorHeader.ResourcesDirectory;return p.GetSectionData(d.RelativeVirtualAddress).GetContent(0,d.Size).ToArray();}
 Console.WriteLine("CHECK managed resources equal="+Res(x).SequenceEqual(Res(y)));
 byte[] Normal(PEReader p){var m=p.GetMetadata();var b=m.GetContent().ToArray();var md=p.GetMetadataReader();var id=md.GetGuid(md.GetModuleDefinition().Mvid).ToByteArray();int i=b.AsSpan().IndexOf(id);if(i>=0)Array.Clear(b,i,16);return b;}
 Console.WriteLine("CHECK metadata except MVID equal="+Normal(x).SequenceEqual(Normal(y)));
}
'@ | Set-Content Program.cs
& $dotnet run --project Inspect.csproj -c Release -p:NuGetAudit=false
Set-Location $source

cargo metadata --locked --filter-platform $target --format-version 1 | Set-Content "$root/cargo.json" -Encoding utf8
Set-Location $root
@'
import json,zipfile,hashlib,shutil,re,sys,xml.etree.ElementTree as ET
from pathlib import Path
p=Path('portable');z=zipfile.ZipFile('published.zip'); sha=lambda b:hashlib.sha256(b).hexdigest(); write=lambda f,o:(p/f).write_text(json.dumps(o,indent=2),encoding='utf8')
def compare(a,b,path=''):
 if isinstance(a,dict) and isinstance(b,dict):
  for k in sorted(a.keys()|b.keys()):
   if k not in a or k not in b:yield path+'/'+k+' missing side'
   else:yield from compare(a[k],b[k],path+'/'+k)
 elif a!=b:yield path+' '+str(a)[:90]+' vs '+str(b)[:90]
for f in ['S4Bridge.deps.json','S4Bridge.runtimeconfig.json']:
 a=json.loads(z.read(f));b=json.loads((p/f).read_bytes());d=list(compare(a,b));print('CHECK',f,'semantic differences',len(d),[s for s in d if '/fileVersion 0.0.0.0 vs ' not in s], 'fileVersion-only',sum('/fileVersion 0.0.0.0 vs ' in s for s in d))
 if 'deps' in f:
  assets={Path(k).name for pkg in b['targets'][b['runtimeTarget']['name']].values() for typ in ['runtime','native'] for k in pkg.get(typ,{}) if k.endswith(('.dll','.exe'))};print('CHECK declared runtime assets',len(assets),'absent',sorted(k for k in assets if not (p/k).exists())[:20])

import struct
# Compare native resources by type/name/language, ignoring PE layout and directory timestamps.
def scan(b):
 u=lambda i:struct.unpack_from('<I',b,i)[0];h=lambda i:struct.unpack_from('<H',b,i)[0];pe=u(60);base=pe+24+h(pe+20);secs={};leaves={}
 for i in range(h(pe+6)):
  j=base+40*i;name=b[j:j+8].rstrip(b'\0').decode();size,va,raw,ptr=struct.unpack_from('<4I',b,j+8);secs[name]=(size,va,raw,ptr)
 def pos(rva):return next(ptr+rva-va for size,va,raw,ptr in secs.values() if va<=rva<va+raw)
 if '.rsrc' in secs:
  root=secs['.rsrc'][3]
  def rec(j,k):
   if len(k)>4:raise ValueError('resource depth')
   for i in range(h(j+12)+h(j+14)):
    a=j+16+i*8;tag=u(a);v=u(a+4);off=root+(v&0x7fffffff);key=k+(tag,)
    if v>>31:rec(off,key)
    else:
     start=pos(u(off));leaves[key]=b[start:start+u(off+4)]
  rec(root,())
 return secs,leaves
for f in ['S4Bridge.exe','S4Bridge.dll','Resources/s4mk3-hid-midi-bridge.exe']:
 a=z.read(f);b=(p/f).read_bytes();sa,ra=scan(a);sb,rb=scan(b);diff=[k for k in ra.keys()|rb.keys() if ra.get(k)!=rb.get(k)];print('CHECK resource leaves',f,len(ra),len(rb),'changed',diff[:12]);
 for key in diff[:3]:
  if key[0]==24:
   norm=lambda data:data.replace(b'\r\n',b'\n').strip().lstrip(b'\xef\xbb\xbf')
   print('CHECK Windows manifest',f,'normalized equal',norm(ra[key])==norm(rb[key]),'lengths',len(ra[key]),len(rb[key]));print('CHECK XML equal',ET.canonicalize(norm(ra[key]),strip_text=True)==ET.canonicalize(norm(rb[key]),strip_text=True))
  if key[0]==16:
   strings=lambda q:set(re.findall(r'[ -~]{4,}',q.decode('utf-16le','ignore')));l=strings(ra.get(key,b''));r=strings(rb.get(key,b''));print('CHECK version delta',sorted(l-r)[:6],sorted(r-l)[:6])
 if f.startswith('Resources'):
  for label,v,sec in [('published',a,sa),('independent',b,sb)]:
   print('CHECK worker',label,'sections',[(k,x[0]) for k,x in sec.items()][:25],'markers',[q for q in ['mingw','winpthread','windows-gnu','windows-msvc','GCC:','rustc/6b00bc388','LLVM','lld-link'] if q.lower().encode() in v.lower()]);print('CHECK worker DLL strings',label,sorted(set(re.findall(rb'[a-zA-Z0-9_.-]{3,40}\.dll\x00',v,re.I)))[:35])
 if f.endswith('.dll'):
  strings=lambda q:set(re.findall(rb'[A-Za-z0-9/+_.:-]{6,}',q));l=strings(a);r=strings(b);print('CHECK unique DLL strings',len(l-r),len(r-l),[v[:90] for v in sorted(l-r)[:8]],[v[:90] for v in sorted(r-l)[:8]])

old=json.loads(z.read('rust-license-manifest.json'));meta=json.loads(Path('cargo.json').read_bytes());pkgs=meta['packages'];ids={x['id'] for x in meta['resolve']['nodes']};pkgs=[x for x in pkgs if x['id'] in ids];keys=lambda arr:{x['name']+'@'+x['version'] for x in arr};prior=keys(old['packages']);actual=keys(pkgs);print('CHECK published target',old.get('platform'),'MSVC metadata',len(actual),'old',len(prior),'only old',len(prior-actual),sorted(prior-actual)[:20],'only new',len(actual-prior),sorted(actual-prior)[:20]);print('CHECK target-specific',sorted(k for k in actual if 'mingw' in k or 'windows_x86_64' in k))
pattern=re.compile(r'^(licen[sc]e|copyright|copying|notice|unlicense|authors|third.party)',re.I)
def save(group,key,name,data):
 dest=p/'notices'/group/key/Path(name).name;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data);return dest.relative_to(p).as_posix()
rust=[]
for x in pkgs:
 root=Path(x['manifest_path']).parent;key=x['name']+'/'+x['version'];files=[q for q in root.iterdir() if q.is_file() and pattern.search(q.name)];files+=[q for q in (root/'LICENSES').glob('*') if q.is_file()];notices=[save('rust',key,q.name,q.read_bytes()) for q in files];rust.append(dict(name=x['name'],version=x['version'],license=x['license'],manifest_sha256=sha(Path(x['manifest_path']).read_bytes()),notices=notices))
write('rust-license-manifest.json',dict(platform='x86_64-pc-windows-msvc',scope='Cargo metadata including build dependencies; evaluation only',packages=rust))
nu=[]
for q in Path('nuget').rglob('*.nupkg'):
 with zipfile.ZipFile(q) as n:
  xml=ET.fromstring(n.read(next(k for k in n.namelist() if k.endswith('.nuspec'))));get=lambda k:xml.findtext('.//{*}'+k);lic=get('license');files=[k for k in n.namelist() if not k.endswith('/') and (pattern.search(Path(k).name) or k==lic)];nu.append(dict(name=get('id'),version=get('version'),license=lic or get('licenseUrl'),sha256=sha(q.read_bytes()),notices=[save('nuget',get('id')+'/'+get('version'),k,n.read(k)) for k in files]))
write('nuget-license-manifest.json',nu)
for label,arr in [('Rust',rust),('NuGet',nu)]:
 gaps=[x['name'] for x in arr if not x['notices']];print('CHECK',label,'packages',len(arr),'without package notice files',len(gaps),gaps[:25])

# Only license documents from the verified reference, never binaries. Keep provenance separate.

# Include nested third-party notices from Cargo sources, preserving their relative paths.
for pkg,x in zip(pkgs,rust):
 base=Path(pkg['manifest_path']).parent
 if pkg['name'] not in ['hidapi','regex-syntax','tracing-core']:continue
 for q in base.rglob('*'):
  if not q.is_file() or not pattern.search(q.name) or q.parent==base:continue
  path='notices/rust/'+x['name']+'/'+x['version']+'/'+q.relative_to(base).as_posix()
  (p/path).parent.mkdir(parents=True,exist_ok=True);(p/path).write_bytes(q.read_bytes());x['notices'].append(path);print('CHECK nested notice',path)
for name in ['Microsoft.NETCore.App.Host.win-x64','Microsoft.WindowsDesktop.App.Ref']:
 base=Path('sdk/packs')/name/'10.0.14'
 if not base.exists():continue
 files=[save('nuget',name+'/10.0.14',q.name,q.read_bytes()) for q in base.iterdir() if q.is_file() and pattern.search(q.name)]
 nu.append(dict(name=name,version='10.0.14',source='verified SDK pack',notices=files))

index=[]
for group,arr in [('rust',rust),('nuget',nu)]:
 for x in arr:
  prefix='notices/'+group+'/'+x['name']+'/'+x['version']+'/'
  for path in z.namelist():
   if not path.startswith(prefix) or (p/path).exists():continue
   leaf=path[len(prefix):]
   if not re.fullmatch(r'(?i)(licen[cs]e|notice|copying|unlicense|third-party|sdk_license|copyright)[a-z0-9._-]*',leaf):continue
   raw=z.read(path)
   if b'\0' in raw or raw.startswith(b'MZ') or len(raw)>3000000:continue
   (p/path).parent.mkdir(parents=True,exist_ok=True);(p/path).write_bytes(raw);x['notices'].append(path);index.append(dict(path=path,sha256=sha(raw),source='verified reference license text only'))
 print('CHECK remaining without notice',group,[x['name'] for x in arr if not x['notices']]);print('CHECK supplemented',group,[x['path'] for x in index if x['path'].startswith('notices/'+group+'/')][:28])
write('notice-provenance.json',index);write('nuget-license-manifest.json',nu);write('rust-license-manifest.json',dict(platform='x86_64-pc-windows-msvc',scope='Cargo metadata including build dependencies; evaluation only',packages=rust))

(p/'PACKAGE-STATUS.txt').write_text('Independent evaluation only. Unsigned Windows x64 self-contained .NET host. Extract entire folder. External MIDI services and hardware not bundled. License review incomplete. Do not redistribute.')
write('runtime-manifest.json',dict(rid='win-x64',runtime='10.0.14',files=[dict(Path=q.relative_to(p).as_posix(),Bytes=q.stat().st_size,Sha256=sha(q.read_bytes())) for q in sorted(p.rglob('*')) if q.is_file()]))
'@ | Set-Content audit.py
python audit.py

$builtZip = Join-Path $root 'independent-win-x64.zip'
[IO.Compression.ZipFile]::CreateFromDirectory($publish, $builtZip)
$built = Get-ZipInventory $builtZip
Write-Host "Independent ZIP SHA256 $((Get-FileHash -LiteralPath $builtZip).Hash)"

$testDir = Join-Path $root 'validation'
[IO.Compression.ZipFile]::ExtractToDirectory($builtZip,$testDir)
$manifest=Get-Content "$testDir/runtime-manifest.json" -Raw | ConvertFrom-Json
foreach($row in $manifest.files){if((Get-FileHash -LiteralPath (Join-Path $testDir $row.Path)).Hash -ne $row.Sha256){throw 'Integrity failure'}}
if($manifest.files.Count+1 -ne $built.Count){throw 'Manifest count mismatch'}
Write-Host "CHECK verified $($manifest.files.Count) files after extraction"
Set-Location $testDir
& './Resources/s4mk3-hid-midi-bridge.exe' --midi-backend bloop --generate-mapping "$root/check.djayMidiMapping"
if((Get-FileHash "$root/check.djayMidiMapping").Hash -ne $reference['Resources/S4 MK3 Bridge Windows.djayMidiMapping']){throw 'Mapping mismatch'}
Write-Host 'CHECK clean extraction mapping passed'
Set-Location $root

Set-Location $testDir

& './Resources/s4mk3-hid-midi-bridge.exe' --midi-backend bloop --djay6-assignable --generate-mapping "$root/check6.djayMidiMapping"
if((Get-FileHash "$root/check6.djayMidiMapping").Hash -ne $reference['Resources/S4 MK3 Bridge Windows djay 6.djayMidiMapping']){throw 'Mapping 6 mismatch'}
Write-Host 'CHECK both extracted mappings passed'
# Start only the independently built desktop host in the disposable VM. No device interaction.
$hostProcess=Start-Process -FilePath "$testDir/S4Bridge.exe" -WorkingDirectory $testDir -PassThru
try {
 Start-Sleep -Seconds 12
 $hostProcess.Refresh()
 Write-Host "CHECK desktop exited=$($hostProcess.HasExited) window=$($hostProcess.MainWindowHandle -ne 0) responding=$($hostProcess.Responding) exitCode=$($hostProcess.ExitCode)"
} finally {if(!$hostProcess.HasExited){$hostProcess.Kill($true);$hostProcess.WaitForExit()}}

Set-Location $root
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

# Separate diagnostic only. Do not mix GNU outputs into the MSVC distribution.
Set-Location $source
$gnu='x86_64-pc-windows-gnu'
$gcc=Get-Command gcc.exe -ErrorAction SilentlyContinue
if($gcc){
 & $gcc.Source -dumpmachine
 & $gcc.Source --version
 rustup target add $gnu --toolchain $env:RUSTUP_TOOLCHAIN
 $env:CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=$gcc.Source
 $env:CC_x86_64_pc_windows_gnu=$gcc.Source
 cargo fetch --locked --target $gnu
 cargo build --frozen --release --target $gnu --bin s4mk3-hid-midi-bridge
 $probe=Join-Path $source "target/$gnu/release/s4mk3-hid-midi-bridge.exe"
 Write-Host "CHECK GNU bytes $((Get-Item $probe).Length) SHA256 $((Get-FileHash $probe).Hash)"
 Set-Location $root
 @'
import zipfile,struct,sys
for b in [zipfile.ZipFile('published.zip').read('Resources/s4mk3-hid-midi-bridge.exe'),open(sys.argv[1],'rb').read()]:
 o=struct.unpack_from('<I',b,60)[0];n=struct.unpack_from('<H',b,o+6)[0];s=o+24+struct.unpack_from('<H',b,o+20)[0];print('CHECK GNU versus published sections',[(b[i:i+8].rstrip(b'\0'),struct.unpack_from('<I',b,i+8)[0]) for i in range(s,s+40*n,40)][:20])
'@ | Set-Content gnu.py
 python gnu.py $probe
} else { Write-Host 'CHECK GNU compiler unavailable' }

if ($differences.Count) { throw "Review required for $($differences.Count) discrepancies. See inventory above." }
