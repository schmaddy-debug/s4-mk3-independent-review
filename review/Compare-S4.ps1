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

$commit = 'd63770c0ae136d99d1a7a98571288ce86698f713'
$repo = 'jtoronto/S4MK3-HID-MIDI-BRIDGE'
$root = Join-Path $env:RUNNER_TEMP 's4-review'
New-Item -ItemType Directory -Path $root | Out-Null
Set-Location $root
$source = Join-Path $root "S4MK3-HID-MIDI-BRIDGE-$commit"
$env:CARGO_HOME = Join-Path $root 'cargo'
Receive-VerifiedFile "https://github.com/$repo/releases/download/v0.6.0-beta.1/S4-MK3-Bridge-0.6.0-beta.1-win-x64.zip" 'published.zip' 'CFD16FBDDDAA4B8DD9BA4A5FAC0AD07728314D2BE57FA5E4A0F09134949B4F73'
Receive-VerifiedFile "https://codeload.github.com/$repo/zip/$commit" 'source.zip' '7A2AEE630ED6DAD73FFC88656C7D802848F8D8DFF2C94C5D2296016BDAE21D19'
[IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $root 'source.zip'), $root)
Confirm-Digest "$source/Cargo.lock" 'D752FF8369C46CDF29F62E012F7B86797BCF89FE7972877BFBC00273D1A25A3A'

# Disposable standard hosted Windows only. No release, upload, credential or host app.
$gnu='x86_64-pc-windows-gnu'
$worker='s4mk3-hid-midi-bridge'
$env:RUSTUP_TOOLCHAIN='1.88.0-x86_64-pc-windows-msvc'
rustup toolchain install $env:RUSTUP_TOOLCHAIN --profile minimal --no-self-update
rustup target add $gnu --toolchain $env:RUSTUP_TOOLCHAIN
$compiler=rustc -Vv
$compiler
if($compiler -notcontains 'commit-hash: 6b00bc3880198600130e1cf62b8f8a93494488cc'){throw 'Unexpected Rust compiler'}
cargo -V
$gcc=(Get-Command gcc.exe).Source
& $gcc --version
& $gcc -dumpmachine
$tool='llvm-mingw-20261202-ucrt-x86_64'
Receive-VerifiedFile "https://github.com/mstorsjo/llvm-mingw/releases/download/20261202/$tool.zip" 'llvm.zip' '89853ceeae5863c9e69b13576d0da910b586aff5b250a3a4c2951cd71b497158'
& 7z.exe x -y -bd -bso0 llvm.zip
$llvm=Join-Path $root $tool
$clang=Join-Path $llvm 'bin/x86_64-w64-mingw32-clang.exe'
& $clang --version
& "$llvm/bin/ld.lld.exe" --version
$compat=New-Item -ItemType Directory "$root/compat"
# The windows-gnu target requests GCC library names. Map those to the LLVM equivalents for this probe only.
foreach($pair in @(@('libclang_rt.builtins-x86_64.a','libgcc.a'),@('libunwind.a','libgcc_eh.a'))){
 $lib=Get-ChildItem $llvm -Recurse -File -Filter $pair[0] | Where-Object { $_.FullName.Replace('\','/').EndsWith('/x86_64-w64-mingw32/lib/libunwind.a') -or $_.FullName.Replace('\','/').EndsWith('/windows/libclang_rt.builtins-x86_64.a') } | Select-Object -First 1
 if(!$lib){Get-ChildItem $llvm -Recurse -File -Filter $pair[0] | ForEach-Object {Write-Host $_.FullName};Write-Host 'No alias for missing Windows x64 runtime component'}
 if($lib){Write-Host "AUDIT runtime alias $($lib.FullName) -> $($pair[1])";Copy-Item -LiteralPath $lib.FullName -Destination "$root/compat/$($pair[1])"}
}
$ldFlags=@('-C',"linker=$clang",'-C','link-self-contained=no','-L',"native=$root/compat",'-C','link-arg=-Wl,--no-insert-timestamp')
'fn main(){println!("link probe");}' | Set-Content smoke.rs -Encoding utf8
$PSNativeCommandUseErrorActionPreference=$false
rustc smoke.rs --target $gnu @ldFlags -o smoke.exe
$useLLVM=($LASTEXITCODE -eq 0)
$PSNativeCommandUseErrorActionPreference=$true
Write-Host "AUDIT LLVM-MinGW link probe=$useLLVM"
@'
capstone==5.0.6 --hash=sha256:761c3deae00b22ac697081cdae1383bb90659dd0d79387a09cf5bdbb22b17064
pefile==2024.8.26 --hash=sha256:76f8b485dcd3b1bb8166f1128d395fa3d87af26360c2358fb75b80019b957c6f
'@ | Set-Content requirements.txt
python -m pip install --disable-pip-version-check --no-deps --only-binary=:all: --require-hashes --target "$root/inspectlib" -r requirements.txt
Set-Location $source
$env:CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=$gcc
$env:CC_x86_64_pc_windows_gnu=$gcc
cargo fetch --locked --target $gnu --target x86_64-pc-windows-msvc
cargo metadata --locked --filter-platform $gnu --format-version 1 | Set-Content "$root/meta.json" -Encoding utf8
cargo tree --frozen --target $gnu --edges normal --prefix none --format '{p}' | Sort-Object -Unique | Set-Content "$root/normal.txt"

@'
import sys,os,re,struct,json,zipfile,hashlib,collections,subprocess,shutil
from pathlib import Path
sys.path.insert(0,str(Path('inspectlib').resolve()))
import pefile,capstone
H=lambda b:hashlib.sha256(b).hexdigest()
Z=zipfile.ZipFile('published.zip');P=Z.read('Resources/s4mk3-hid-midi-bridge.exe')
assert H(P)=='dc0f223da35443d7a9ad57bfd740ec9234355082f7237af1a5563d6125c93060'
def audit(*args):
 s=' '.join(map(str,args));print('AUDIT',s,flush=True)
 with open(os.environ['GITHUB_STEP_SUMMARY'],'a',encoding='utf8') as f:f.write('- '+s.replace('\n',' ')[:1300]+'\n')
if sys.argv[1]=='licenses':
 m=json.loads(Path('meta.json').read_bytes());pm=json.loads(Z.read('rust-license-manifest.json'));old=pm['packages'];idx=lambda rows:{(x['name'],x['version']):x for x in rows};a=idx(old);b=idx(m['packages']);audit('Cargo',pm.get('platform'),'published and resolved',len(a),len(b),'published only',sorted(a.keys()-b.keys())[:12],'build only',sorted(b.keys()-a.keys())[:12]);audit('manifest schema',sorted(old[0].keys()));print('AUDIT first entry',str(old[0])[:650])
 normal=set(re.findall(r'^([\w-]+) v([^\s]+)',Path('normal.txt').read_text(encoding='utf-8-sig'),re.M));audit('normal dependency names and versions including root',len(normal));audit('selected versions',sorted(k for k in b if k[0] in ['mio','wgpu','naga','hidapi','windows_x86_64_gnu','tokio','encdr','nusb','process-wrap','midir','interprocess']))
 pack=Path('worker-evaluation');pack.mkdir(exist_ok=True);records=[];unmatched=[];checked=0;refonly=[];gaps=[];hashdiff=[]
 import tomllib,urllib.request
 locked=idx(tomllib.loads((Path(m['workspace_root'])/'Cargo.lock').read_text())['package']);checks=0;bad=[];vcsfound=[]
 for k,entry in a.items():
  dig=entry.get('cargo_lock_checksum');lk=locked.get(k,{}).get('checksum')
  if dig or lk:
   checks+=1
   if not dig or not lk or dig.lower()!=lk.lower():bad.append(k)
 audit('registry checksums compared',checks,'mismatched',bad[:12]);print('AUDIT nonregistry sources',[(k,b[k]['source']) for k in b if not locked.get(k,{}).get('checksum')])
 def from_source(pkg,base,sub,raw,orig):
  name=pkg['name'];pin=base/'.cargo_vcs_info.json';git=(json.loads(pin.read_bytes())['git']['sha1'] if pin.exists() else (pkg.get('source') or '').split('#')[-1]);repository=(pkg.get('repository') or '').rstrip('/').removesuffix('.git');print('AUDIT NOTICE provenance',name,repository,git,str(orig.get('notice_provenance'))[:500])
  if name=='encdr':repository='https://github.com/RufusIbiza/Encdr'
  if not re.fullmatch(r'https://github.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+',repository) or not re.fullmatch('[a-f0-9]{40}',git):return None
  for parent in [base,base.parent,base.parent.parent]:
   if name=='encdr' and (parent/sub).is_file() and (parent/sub).read_bytes()==raw:return 'pinned Encdr checkout '+git
  for leaf in dict.fromkeys([sub,sub+'.md','LICENSE','LICENSE.md']):
   url=repository.replace('github.com','raw.githubusercontent.com')+'/'+git+'/'+leaf
   try:
    with urllib.request.urlopen(url,timeout=10) as response:data=response.read(800000)
    if data==raw:return url
   except OSError:pass
  return None
 def put(k,data,origin):
  f=pack/k;assert f.resolve().is_relative_to(pack.resolve());f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(data);records.append(dict(path=k,sha256=H(data),origin=origin))
 for k,pkg in sorted(b.items()):
  name,version=k;path=Path(pkg['manifest_path']);base=path.parent;prefix='notices/rust/'+name+'/'+version+'/';orig=a.get(k,{});wanted=orig.get('manifest_sha256')
  if wanted:
   checked+=1
   if wanted.lower()!=H(path.read_bytes()):unmatched.append(name)
  files={q.relative_to(base).as_posix():q for q in base.iterdir() if q.is_file() and re.match(r'(?i)^(licen[sc]e|copyright|copying|unlicense|notice|third-party)',q.name)}
  for f in Z.namelist():
   if not f.startswith(prefix) or f.endswith('/'):continue
   sub=f[len(prefix):];assert '..' not in sub and ':' not in sub and '\\' not in sub
   q=base/sub
   if q.is_file():files[sub]=q
   elif re.fullmatch(r'(?i)(license|copying|notice|unlicense)[a-z0-9._-]*',sub):
    raw=Z.read(f);assert b'\x00' not in raw and not raw.startswith(b'MZ');origin=from_source(pkg,base,sub,raw,orig)
    if origin:vcsfound.append((name,sub,origin))
    else:refonly.append(f)
    put(f,raw,origin or 'verified release notice for '+name+' '+version)
  for sub,q in files.items():
   key=prefix+sub;raw=q.read_bytes();put(key,raw,'Cargo source')
   if key in Z.namelist() and H(raw)!=H(Z.read(key)):hashdiff.append(key)
  if not any(r['path'].startswith(prefix) for r in records):gaps.append(name)
 audit('source notices independently confirmed',len(vcsfound));print('AUDIT originals',vcsfound)
 audit('manifest digests checked',checked,'unequal',unmatched[:25]);audit('notice gaps',gaps,'unequal texts',hashdiff[:12],'supplemental reference texts',refonly)
 llvm=Path(sys.argv[2]);files=[q for q in llvm.rglob('*') if q.is_file() and re.match(r'(?i)^(license|copying|notice)',q.name)];hashes={H(q.read_bytes()):q for q in files};audit('toolchain license files',[(str(q.relative_to(llvm)),H(q.read_bytes())[:10]) for q in files][:18]);hits=[];other=[]
 for path in Z.namelist():
  if not path.startswith('notices/llvm-mingw/') or path.endswith('/'):continue
  key=H(Z.read(path));q=hashes.get(key)
  if q:put(path,q.read_bytes(),'pinned LLVM-MinGW');hits.append(Path(path).name)
  else:other.append(Path(path).name)
 for q in files:
  if 'x86_64-w64-mingw32' in q.parts and H(q.read_bytes()) not in {r['sha256'] for r in records}:put('notices/llvm-mingw/current/'+q.relative_to(llvm).as_posix(),q.read_bytes(),'pinned LLVM-MinGW')
 audit('LLVM-MinGW exact source notices',hits,'unmatched release notices',other);audit('GNU target notice paths',[r['path'] for r in records if '/windows_x86_64_gnu/' in r['path']]);audit('all notice files',len(records))
 (pack/'worker-notices.json').write_text(json.dumps(dict(scope='internal evaluation only',records=records,packages=[dict(name=k[0],version=k[1],license=pkg['license'],manifest=H(Path(pkg['manifest_path']).read_bytes()),normal=k in normal) for k,pkg in sorted(b.items())]),indent=2),encoding='utf8');sys.exit(0)
md=capstone.Cs(capstone.CS_ARCH_X86,capstone.CS_MODE_64)
rd=lambda b,i:struct.unpack_from('<I',b,i)[0]
D=collections.Counter
class Image:
 def __init__(self,title,raw):
  self.title=title;self.b=raw;p=self.pe=pefile.PE(data=raw,fast_load=True);p.parse_data_directories(directories=[1,2,6,13]);o=p.OPTIONAL_HEADER;self.base=o.ImageBase;self.S={s.Name.rstrip(b'\0').decode():s for s in p.sections};self.iat={};self.syms={};self.funs={};self.rels={};self.errors=0;self.decoded=0
  for table in ['DIRECTORY_ENTRY_IMPORT','DIRECTORY_ENTRY_DELAY_IMPORT']:
   for mod in getattr(p,table,[]):
    for imp in mod.imports:self.iat[imp.address-self.base]=mod.dll.lower().decode()+':'+(imp.name.decode() if imp.name else str(imp.ordinal))
  fs=p.FILE_HEADER;ptr=fs.PointerToSymbolTable;cnt=fs.NumberOfSymbols;strings=ptr+18*cnt;i=0;self.own={};start=self.S['.text'].VirtualAddress
  while ptr and i<cnt:
   j=ptr+18*i;name,val,sec,typ,cl,aux=struct.unpack_from('<8sIhHBB',raw,j);i+=1+aux
   if sec<1 or sec>len(p.sections) or p.sections[sec-1].Name.rstrip(b'\0')!=b'.text':continue
   if name.startswith(b'\0\0\0\0'):
    k=strings+rd(name,4);name=raw[k:raw.find(b'\0',k,k+4096)]
   name=name.rstrip(b'\0').decode('ascii','replace');name=re.sub(r'\.llvm\.\d+$','',name);name=re.sub(r'17h[0-9a-f]{16}E$','E',name)
   if name and not name.startswith(('.','$','Ltmp')):self.syms[start+val]=name
  sec=self.S['.pdata'];dat=raw[sec.PointerToRawData:sec.PointerToRawData+sec.Misc_VirtualSize];self.ranges={a:b for a,b,u in struct.iter_unpack('<III',dat[:len(dat)//12*12]) if a>=start and b>a and b<=start+self.S['.text'].Misc_VirtualSize}
  audit(title,'bytes',len(raw),'SHA256',H(raw),'symbols',cnt,'text names',len(self.syms),'unwind ranges',len(self.ranges),'resource RVA/size',o.DATA_DIRECTORY[2].VirtualAddress,o.DATA_DIRECTORY[2].Size,'link version',str(o.MajorLinkerVersion)+'.'+str(o.MinorLinkerVersion),'DLL characteristics',hex(o.DllCharacteristics),'timestamp',fs.TimeDateStamp,'import count',len(set(self.iat.values())))
  audit(title,'sections',[(k,s.Misc_VirtualSize) for k,s in self.S.items()][:24]);audit(title,'compiler markers',sorted(set(re.findall(rb'rustc[/\\]([0-9a-f]{40})',raw)))[:4]);print('AUDIT symbols',list(self.syms.values())[:5], [n for n in self.syms.values() if 's4mk3' in n][:3]);print('AUDIT DLLs',sorted({i.split(':')[0] for i in self.iat.values()}));print('AUDIT paths',sorted(set(re.findall(rb'[a-zA-Z0-9_-]+-[0-9]+\.[0-9]+\.[0-9]+(?=[/\\]src[/\\])',raw)))[:90])
  buf=bytearray(raw);off=p.DOS_HEADER.e_lfanew;buf[off+8:off+12]=bytes(4);buf[off+88:off+92]=bytes(4);self.norm=H(buf);audit(title,'timestamp+checksum normalized',self.norm,'code SHA256',H(self.S['.text'].get_data()))
 def scan(self):
  sec=self.S['.text'];bias=sec.PointerToRawData-sec.VirtualAddress;buf=self.b;regions=[(s.VirtualAddress,s.VirtualAddress+s.Misc_VirtualSize,k,s.PointerToRawData-s.VirtualAddress) for k,s in self.S.items()];rip=re.compile(r'\[rip(?: ([+-]) (0x[0-9a-f]+|\d+))?\]');intern={};self.funcname={};self.targets={}
  def ref(t):
   if t in intern:return intern[t]
   if t in self.iat:v='I:'+self.iat[t]
   elif t in self.syms:v='F:'+self.syms[t]
   elif t in self.ranges:v='F:unnamed'
   else:
    v='external'
    for lo,hi,key,add in regions:
     if lo<=t<hi:
      v=key
      if key=='.rdata':v+=':'+H(buf[t+add:t+add+16])[:24]
      break
   intern[t]=v;return v
  for lo,hi in self.ranges.items():
   data=buf[lo+bias:hi+bias];shape=[];refs=[];used=0
   for addr,size,op,arg in md.disasm_lite(data,lo):
    used+=size
    if (op=='call' or op.startswith('j') or op.startswith('loop')) and arg.startswith('0x'):
     dst=int(arg,16)
     if lo<=dst<hi:arg='self+'+str(dst-lo)
     else:arg='outside';refs.append(ref(dst))
    elif 'rip' in arg:
     m=rip.search(arg)
     if m:
      dst=addr+size+(int(m[2] or '0',0)*(-1 if m[1]=='-' else 1));arg=arg[:m.start()]+'[rip]'+arg[m.end():];refs.append(ref(dst))
    shape.append(op+' '+arg)
   if used!=len(data):self.errors+=1;continue
   self.decoded+=used;name=self.syms.get(lo,'');h=H('\n'.join(shape).encode());hr=H((h+'\n'+'\n'.join(refs)).encode());self.funs[lo]=(H(data),h,hr,used);self.funcname[lo]=name;self.targets[lo]=refs
  audit(self.title,'decoded ranges',len(self.funs),'bytes',self.decoded,'partial excluded',self.errors,'named',sum(bool(n) for n in self.funcname.values()),'worker named',sum('s4mk3' in n for n in self.funcname.values()))
 def diff(self,other):
  title=self.title+' vs '+other.title;x=set(self.iat.values());y=set(other.iat.values());audit(title,'imports exclusive counts',len(x-y),len(y-x));print('AUDIT',title,'exclusive imports',sorted(x-y)[:38],sorted(y-x)[:38]);audit(title,'normalized file equal',self.norm==other.norm)
  for ix,label in enumerate(('raw','layout normalized','with reference context')):
   left=D(v[ix] for v in self.funs.values());right=D(v[ix] for v in other.funs.values());both=left&right;covered=0
   for v in self.funs.values():
    if both[v[ix]]:covered+=v[3];both[v[ix]]-=1
   audit(title,label,'paired',sum((left&right).values()),'of',len(self.funs),'and',len(other.funs),'first image paired bytes',covered,'of',self.decoded)
  def unique(obj):
   cnt=D(obj.funcname.values());return {n:obj.funs[a] for a,n in obj.funcname.items() if n and cnt[n]==1 and 's4mk3' in n}
  l=unique(self);r=unique(other);over=l.keys()&r.keys();diff=sorted(k for k in over if l[k][1]!=r[k][1]);audit(title,'unique worker symbols',len(l),len(r),'shared',len(over),'raw/normalized/context same',[sum(l[k][i]==r[k][i] for k in over) for i in range(3)]);print('AUDIT different worker shapes',[(k[:120],l[k][3],r[k][3]) for k in diff[:14]]);print('AUDIT worker only',sorted(l.keys()-r.keys())[:6],sorted(r.keys()-l.keys())[:6]);

def detail(img):
 # COFF symbol extents supplement unwind ranges for leaf routines. Never count ambiguous tails as exact bodies.
 text=img.S['.text'];base=text.VirtualAddress;end=base+text.Misc_VirtualSize;off=text.PointerToRawData-base;syms=sorted(img.syms);result={};ranges=img.ranges;blob=img.b
 regions=[(s.VirtualAddress,s.VirtualAddress+s.Misc_VirtualSize,k,s.PointerToRawData-s.VirtualAddress) for k,s in img.S.items()]
 def loc(t):
  for lo,hi,key,add in regions:
   if lo<=t<hi:return key,t+add
  return 'outside',0
 import bisect
 starts=sorted(img.syms)
 def destination(t):
  if t in img.iat:return 'import:'+img.iat[t]
  if t in img.syms:return 'symbol:'+img.syms[t]
  if base<=t<end:
   i=bisect.bisect_right(starts,t)-1
   if i>=0:return 'text:'+img.syms[starts[i]]+'+'+str(t-starts[i])
  return None
 def mem(t,n):
  sect,pos=loc(t)
  if sect=='outside':return b''
  sz=img.S[sect].SizeOfRawData;rel=t-img.S[sect].VirtualAddress
  return blob[pos:pos+max(0,min(n,sz-rel))].ljust(n,b'\0')
 def address(q):return int.from_bytes(q,'little')-img.base
 def label(t):
  d=destination(t)
  if d:return d
  sect,pos=loc(t)
  if sect not in ('.rdata','.data'):return sect
  data=mem(t,16);p=address(data[:8]);size=int.from_bytes(data[8:],'little');key=sect+':'
  if 0<size<600 and loc(p)[0]=='.rdata':
   s=mem(p,size).replace(b'\\',b'/')
   if s.endswith(b'.rs'):
    for marker in (b'/registry/src/',b'/git/checkouts/',b'/src/'):
     if marker in s:s=s.split(marker,1)[1];break
    return 'rustpath:'+s.decode('utf8','replace')+':'+mem(t+16,8).hex()
  jumps=[t+x for x in struct.unpack('<4i',data)]
  if all(base<=v<end for v in jumps):return 'jump:'+str([destination(v) for v in jumps])
  words=[]
  for v in [data[:8],data[8:]]:
   ptr=address(v);area=loc(ptr)[0]
   if destination(ptr):words.append(destination(ptr))
   elif area in ('.rdata','.data'):
    payload=mem(ptr,16);target=address(payload[:8]);words.append(area+':'+(destination(target) or payload.replace(b'\\',b'/').hex()))
   else:words.append(v.hex())
  return key+' '.join(words)
 rip=re.compile(r'\[rip(?: ([+-]) (0x[0-9a-f]+|\d+))?\]')
 for i,lo in enumerate(syms):
  name=img.syms[lo]
  if 's4mk3' not in name:continue
  hi=ranges.get(lo,syms[i+1] if i+1<len(syms) else end)
  data=blob[off+lo:off+hi];ops=[];calls=[];datarefs=[];used=0
  for addr,size,op,arg in md.disasm_lite(data,lo):
   used+=size
   if (op=='call' or op.startswith('j') or op.startswith('loop')) and arg.startswith('0x'):
    target=int(arg,16)
    if lo<=target<hi:arg='self+'+str(target-lo)
    else:arg='other';calls.append((len(ops),label(target)))
   elif 'rip' in arg:
    match=rip.search(arg)
    if match:
     t=addr+size+int(match[2] or '0',0)*(-1 if match[1]=='-' else 1);v=label(t);arg=arg[:match.start()]+'[rip]'+arg[match.end():]
     if op=='call' or op.startswith('j'):calls.append((len(ops),v))
     else:datarefs.append((len(ops),v))
   ops.append(op+' '+arg)
  if lo not in ranges:
   while ops and (ops[-1].startswith('int3 ') or ops[-1].startswith('nop ')):ops.pop()
  if 'screens' in name and ('2ni9lifecycle3run' in name or '8ni_decks3run' in name) and len(ops)>400 and img.title in ('published','llvm.exe','metadata.exe'):
   j=1028 if 'lifecycle' in name else 402
   print('TRACE',img.title,name,'window',ops[j-6:j+12],'calls',[(i,x[:220]) for i,x in calls if j-14<=i<j+21],'data',[(i,x[:140]) for i,x in datarefs if j-9<=i<j+15])
   if img.title=='llvm.exe':
    words=[int(x.split('0x')[-1],16) for x in ops[j:j+2] if x.startswith('movabs') and '0x' in x]
    if len(words)==2:
     vals=words+[z-2**64 for z in words]
     for pair in (words,words[::-1]):
      val=pair[0]+(pair[1]<<64);vals.extend([val,val-2**128])
     for ir in Path('.').glob('S4MK3-HID-MIDI-BRIDGE-*/target/x86_64-pc-windows-gnu/release/deps/*.ll'):
      content=ir.read_bytes()
      for val in vals:
       hit=content.find(str(val).encode())
       if hit>=0:print('TRACE IR',ir.name,content[hit-240:hit+380].decode('utf8','replace').replace('\n',' '))
  result[lo]=(name,ops,calls,datarefs,used==len(data),lo in ranges)
 return result

def pairwise(left,right,tag):
 for mode in (True,False):
  L=[v for v in left.values() if v[5]==mode and v[4]];R=[v for v in right.values() if v[5]==mode and v[4]];label=tag+(' unwind' if mode else ' other COFF spans')
  def multiset(arr,depth):return D((v[0],*(tuple(q) for q in v[1:1+depth])) for v in arr)
  matches=[sum((multiset(L,d)&multiset(R,d)).values()) for d in range(4)];audit(label,'worker spans',len(L),len(R),'matched names, instruction forms, incl call context, incl data fingerprints',matches)
  counts=D();changes=[];dataexamples=[];callexamples=[]
  for n in sorted(set(v[0] for v in L)&set(v[0] for v in R)):
   lefts=[v for v in L if v[0]==n];rights=[v for v in R if v[0]==n]
   if len(lefts)!=1 or len(rights)!=1:continue
   _,a,c,e,_,_=lefts[0];_,b,d,f,_,_=rights[0];counts['unique']+=1
   if a!=b:
    changes.append((n[:140],len(a),len(b),[(i,x,y) for i,(x,y) in enumerate(zip(a,b)) if x!=y][:5]));counts['instructions']+=1
   if c!=d:
    counts['calls']+=1
    for (i,x),(j,y) in zip(c,d):
     if x!=y:
      counts['call '+x.split(':')[0]+' > '+y.split(':')[0]]+=1
      if len(callexamples)<6:callexamples.append((n[:85],x[:95],y[:95]))
   if e!=f:
    counts['data']+=1
    for (i,x),(j,y) in zip(e,f):
     if x!=y:
      counts['ref '+x.split(':')[0]+' > '+y.split(':')[0]]+=1
      if len(dataexamples)<6:dataexamples.append((n[:80],x[:80],y[:80]))
  audit(label,'unique symbol deltas',dict(counts));print('DETAIL',label,'ops',changes[:12]);print('DETAIL',label,'call targets',callexamples);print('DETAIL',label,'data',dataexamples)
 audit(tag,'incompletely decoded worker spans',sum(not v[4] for v in left.values()),sum(not v[4] for v in right.values()))
ref=Image('published',P);ref.scan();left=detail(ref)
for fn in sys.argv[1:]:
 img=Image(fn,Path(fn).read_bytes());right=detail(img);pairwise(left,right,fn)
 if fn=='llvm.exe':baseline=right
 if fn=='metadata.exe' and 'baseline' in globals():pairwise(baseline,right,'only-metadata-changed')
 different=set(ref.iat.values())^set(img.iat.values());audit(fn,'import symmetric difference',len(different),sorted(different)[:6]);print('DETAIL',fn,'named symbol delta',len(set(ref.syms.values())-set(img.syms.values())),len(set(img.syms.values())-set(ref.syms.values())))
 if fn in ('llvm.exe','sep.exe','oct.exe','nov.exe'):
  img.scan();ref.diff(img)
  def group(name):
   m=re.match(r'_ZN\d+([a-zA-Z_][a-zA-Z_0-9]*?)(?=\d+[a-zA-Z_]|\d+\$|$)',name)
   if 's4mk3' in name:return 'worker'
   return (m[1][:38] if m else ('generic' if name.startswith('_ZN') else 'C/unnamed'))
  def lookup(im):return D((im.funcname[k],v[1]) for k,v in im.funs.items())
  u=lookup(ref);v=lookup(img);leftonly=u-v;rightonly=v-u
  audit(fn,'matched by symbol plus instructions',sum((u&v).values()),'unpaired on published side',sum(leftonly.values()),'unpaired on build side',sum(rightonly.values()));print('TRACE unmatched',fn,D(group(k) for k,s in leftonly.elements()).most_common(24));print('TRACE unique names published',fn,sorted(set(ref.syms.values())-set(img.syms.values()))[:23]);print('TRACE unique names build',fn,sorted(set(img.syms.values())-set(ref.syms.values()))[:23])


'@ | Set-Content "$root/worker.py"

Set-Location $root
python worker.py licenses $llvm
Set-Location $source
$candidates=@()
$built=Join-Path $source "target/$gnu/release/$worker.exe"
function Build-Worker($label,[string[]]$flags){
 $PSNativeCommandUseErrorActionPreference=$false
 cargo rustc --release --frozen --target $gnu --bin $worker --message-format=json-render-diagnostics -- @flags > "$root/$label.jsonl"
 if($LASTEXITCODE -ne 0){Write-Host "AUDIT $label link failed";return}
 $stats=Get-Content "$root/$label.jsonl" | ConvertFrom-Json | Where-Object { $_.reason -eq 'compiler-artifact' -and $_.target.name -eq $worker }
 Write-Host "AUDIT $label profile $($stats.profile | ConvertTo-Json -Compress) features $($stats.features -join ',')"
 Copy-Item -LiteralPath $built -Destination "$root/$label.exe"
 Write-Host "AUDIT $label SHA256 $((Get-FileHash $built).Hash)"
}
if(!$useLLVM){throw 'LLVM-MinGW unavailable'}
Build-Worker 'llvm' $ldFlags
Build-Worker 'metadata' ($ldFlags+@('-C','metadata=s4_diagnostic_only'))

# Hold the Cargo graph fixed. Relink against historical UCRT runtimes as diagnostics only.
foreach($item in @(
 @('sep','20260922','e3ad77d117a4bea19a7a3b333341824d79a5a371004a10e25b8504e7b3047666'),
 @('oct','20261020','fd5462b7f5d93b2ff981fcd3f9c7e427e47f3203c64ea91c27bcc444eebd74cd'),
 @('nov','20261104','552191b5754c49a5a20723276a6fc56541ea1922c4c50b7b669022333fc1b40f')
)){
 $name,$ver,$pin=$item
 $dir="llvm-mingw-$ver-ucrt-x86_64"
 Set-Location $root
 if((Get-PSDrive -Name D).Free -lt 3500MB){Write-Host 'AUDIT No free room for more diagnostic versions';break}
 Receive-VerifiedFile "https://github.com/mstorsjo/llvm-mingw/releases/download/$ver/$dir.zip" "$name.zip" $pin
 & 7z.exe x -y -bd -bso0 "$name.zip" "$dir/bin/*" "$dir/lib/clang/*" "$dir/x86_64-w64-mingw32/*" "$dir/generic-w64-mingw32/*"
 $base=Join-Path $root $dir
 $cc=Join-Path $base 'bin/x86_64-w64-mingw32-clang.exe'
 & $cc --version
 & "$base/bin/ld.lld.exe" --version
 $aliasDir=New-Item -ItemType Directory "$root/compat-$name"
 $builtins=Get-ChildItem "$base/lib/clang/*/lib/windows/libclang_rt.builtins-x86_64.a" -File | Select-Object -First 1
 Copy-Item -LiteralPath $builtins.FullName -Destination "$aliasDir/libgcc.a"
 Copy-Item -LiteralPath "$base/x86_64-w64-mingw32/lib/libunwind.a" -Destination "$aliasDir/libgcc_eh.a"
 $argsAlt=@('-C',"linker=$cc",'-C','link-self-contained=no','-L',"native=$aliasDir",'-C','link-arg=-Wl,--no-insert-timestamp')
 Set-Location $source
 Build-Worker $name $argsAlt
}
# Compiler IR on the disposable VM for identifying compiler-generated constants.
Set-Location $source
$PSNativeCommandUseErrorActionPreference=$false
if(Test-Path src/lib.rs){cargo rustc --release --frozen --target $gnu --lib -- --emit=llvm-ir,link}
cargo rustc --release --frozen --target $gnu --bin $worker -- @ldFlags --emit=llvm-ir,link
$PSNativeCommandUseErrorActionPreference=$true
Write-Host "AUDIT IR documents $((Get-ChildItem target/$gnu/release/deps/*.ll -ErrorAction SilentlyContinue).Count)"
foreach($name in 'llvm','sep','oct','nov','metadata'){
 if(Test-Path "$root/$name.exe"){$candidates+="$name.exe"}
}
if(!$candidates.Count){throw 'No successful GNU candidate'}
Set-Location $root
python worker.py @candidates
Set-Location $source
$candidates=@($candidates | Where-Object { $_ -ne 'metadata.exe' })
foreach($file in $candidates){
 $env:S4_BRIDGE_TEST_EXECUTABLE=Join-Path $root $file
 Write-Host "AUDIT offline test $file"
 cargo test --frozen --release --target $gnu --test windows_engine_cli -- --test-threads=1
}
Set-Location $root
@'
import sys,zipfile,json,hashlib,subprocess,shutil,os
from pathlib import Path
z=zipfile.ZipFile('published.zip');pack=Path('worker-evaluation');hashfile=lambda q:hashlib.sha256(q.read_bytes()).hexdigest()
for f in sys.argv[1:]:
 for v in [False,True]:
  out=Path(f+str(v)+'.djayMidiMapping');subprocess.run([str(Path(f).resolve()),'--midi-backend','bloop']+(['--djay6-assignable'] if v else [])+['--generate-mapping',str(out.resolve())],check=True,timeout=40);assert out.read_bytes()==z.read('Resources/S4 MK3 Bridge Windows'+(' djay 6' if v else '')+'.djayMidiMapping')
 print('AUDIT',f,'both offline mappings match')
if 'llvm.exe' in sys.argv:
 dst=pack/'s4mk3-hid-midi-bridge.exe';shutil.copyfile('llvm.exe',dst);ref=z.read('Resources/LICENSE.txt');src=next(Path('.').glob('S4MK3-HID-MIDI-BRIDGE-*/LICENSE*'),None)
 if src and src.is_file():shutil.copyfile(src,pack/'LICENSE.txt')
 else:(pack/'LICENSE.txt').write_bytes(ref)
 files={q.relative_to(pack).as_posix():hashfile(q) for q in sorted(pack.rglob('*')) if q.is_file()};(pack/'checksums.json').write_text(json.dumps(files,indent=2));assert all(hashfile(pack/k)==v for k,v in files.items());print('AUDIT ephemeral GNU worker folder verified',len(files),'entries, no upload')
 for v in [False,True]:
  out=Path('verify'+str(v)+'.djayMidiMapping').resolve();subprocess.run([str(dst.resolve()),'--midi-backend','bloop']+(['--djay6-assignable'] if v else [])+['--generate-mapping',str(out)],cwd=pack,check=True,timeout=40);assert out.read_bytes()==Path('llvm.exe'+str(v)+'.djayMidiMapping').read_bytes()
'@ | Set-Content offline.py
python offline.py @candidates
if($candidates -notcontains 'llvm.exe'){throw 'LLVM-MinGW build needs investigation'}
'Offline CLI checks and mapping comparisons completed. No binaries retained. Hash differences are recorded above.' | Add-Content $env:GITHUB_STEP_SUMMARY
