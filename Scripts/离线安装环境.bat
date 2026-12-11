@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "BASALT_INSTALL_SELF=%~f0"
set "PSModulePath=%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
set "BASALT_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "BASALT_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%BASALT_PS%" goto :missingps
"%BASALT_PS%" -NoProfile -NonInteractive -Command "try{[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false);$a=[IO.File]::ReadAllLines($env:BASALT_INSTALL_SELF,[Text.Encoding]::UTF8);$i=[Array]::IndexOf($a,'#--BASALT-OFFLINE--');if($i -lt 0){throw 'Script section missing'}; & ([ScriptBlock]::Create([string]::Join([Environment]::NewLine,$a[($i+1)..($a.Length-1)])));exit $LASTEXITCODE}catch{Write-Host $_.Exception.Message;Write-Host 'Press any key to exit.';exit 1}"
set "BASALT_RC=%ERRORLEVEL%"
goto :finish
:missingps
echo Windows PowerShell 5.1 is required. Press any key to exit.
set "BASALT_RC=1"
:finish
pause >nul
exit /b %BASALT_RC%
#--BASALT-OFFLINE--
$ErrorActionPreference='Stop'
$scriptsDir=[IO.Path]::GetDirectoryName($env:BASALT_INSTALL_SELF)
$root=[IO.Path]::GetDirectoryName($scriptsDir)
$engine=[IO.Path]::Combine($root,'basalt')
$envDir=[IO.Path]::Combine($root,'Env')
$privateBase=[IO.Path]::Combine($envDir,'Python')
$workTemp=[IO.Path]::Combine($envDir,'.tmp')
$venv=[IO.Path]::Combine($envDir,'.venv')
$vp=[IO.Path]::Combine($venv,'Scripts','python.exe')
$script:rows=New-Object 'System.Collections.Generic.List[object]'
function Report([string]$state,[string]$item,[string]$detail){
    $null=$script:rows.Add([pscustomobject]@{State=$state;Item=$item;Detail=$detail})
    $color=@{'提示'='Yellow';'失败'='Red';'已安装'='Green';'已通过'='Green';'已跳过'='Gray'}[$state]
    Write-Host ('[{0}] {1}  {2}' -f $state,$item,$detail) -ForegroundColor $color
}
function Run-Local([string]$file,[string[]]$argv,[string]$cwd){
    $parts=@(foreach ($s in $argv) {
        if ($s.Contains('"')){throw '命令参数含不支持的双引号。'}
        '"'+([regex]::Replace($s,'(\\+)$','$1$1'))+'"'
    })
    $p=New-Object Diagnostics.Process
    try{
        $si=$p.StartInfo
        $si.FileName=$file; $si.Arguments=($parts -join ' '); $si.WorkingDirectory=$cwd
        $si.UseShellExecute=$false; $si.CreateNoWindow=$true; $si.RedirectStandardOutput=$true; $si.RedirectStandardError=$true
        $si.StandardOutputEncoding=[Text.Encoding]::UTF8; $si.StandardErrorEncoding=[Text.Encoding]::UTF8
        $si.EnvironmentVariables['PIP_CONFIG_FILE']='NUL'
        $si.EnvironmentVariables['PIP_NO_INDEX']='1'
        $si.EnvironmentVariables['PIP_DISABLE_PIP_VERSION_CHECK']='1'
        $si.EnvironmentVariables['PYTHONUTF8']='1'
        $si.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
        if([IO.Directory]::Exists($workTemp)){
            foreach($n in 'TEMP','TMP','TMPDIR'){$si.EnvironmentVariables[$n]=$workTemp}
            $si.EnvironmentVariables['PIP_CACHE_DIR']=$workTemp
        }
        $null=$p.Start(); $o=$p.StandardOutput.ReadToEndAsync(); $e=$p.StandardError.ReadToEndAsync()
        $p.WaitForExit()
        return [pscustomobject]@{Code=$p.ExitCode;Text=(($o.Result+[Environment]::NewLine+$e.Result).Trim())}
    } finally{$p.Dispose()}
}
function Invoke-Snippet([string]$python,[string]$code,[string[]]$extra){
    $b=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($code))
    Run-Local $python (@('-I','-B','-c',("import base64;exec(base64.b64decode('"+$b+"'))"))+@($extra)) $engine
}
function Must($r,[string]$what){
    if($r.Code -ne 0){throw ($what+'失败，退出码 '+$r.Code+'。'+[Environment]::NewLine+$r.Text)}
}
function Read-Venv{
    if(![IO.File]::Exists($vp) -or ![IO.File]::Exists((Join-Path $venv 'pyvenv.cfg'))){return}
    if(([IO.File]::GetAttributes($venv) -band [IO.FileAttributes]::ReparsePoint)){return}
    # A moved venv can still launch the Python from its old absolute 'home'.
    $homeLine=[IO.File]::ReadAllLines((Join-Path $venv 'pyvenv.cfg')) | Where-Object {$_ -match '^home\s*='} | Select-Object -First 1
    if(!$homeLine -or ![string]::Equals(($homeLine -split '=',2)[1].Trim(),$privateBase,[StringComparison]::OrdinalIgnoreCase)){return}
    try{
        $code=@'
import sys,sysconfig,struct,json,os
assert sys.implementation.name=="cpython" and sys.prefix!=sys.base_prefix and os.path.samefile(sys.prefix,sys.argv[1])
assert sys.version_info[:3]==(3,12,10) and struct.calcsize("P")==8 and sysconfig.get_platform()=="win-amd64"
assert os.path.samefile(sys.base_prefix,sys.argv[2]) and os.path.samefile(sys._base_executable,os.path.join(sys.argv[2],"python.exe"))
from pathlib import Path
assert "include-system-site-packages = false" in (Path(sys.prefix)/"pyvenv.cfg").read_text(encoding="utf-8").lower()
print(json.dumps(dict(minor=sys.version_info.minor,version=sys.version.split()[0])))
'@
        $r=Invoke-Snippet $vp $code @($venv,$privateBase)
        if($r.Code -eq 0){return (ConvertFrom-Json -InputObject $r.Text -ErrorAction Stop)}
    }catch{return}
}
function Read-Packages{
    $code=@'
import sys,importlib,importlib.metadata as m,json
pins=[("numpy","numpy","2.5.3"),("jinja2","jinja2","3.1.6"),("markupsafe","markupsafe","3.0.3"),("regex","regex","2026.9.10"),("pyyaml","yaml","6.0.3"),("tqdm","tqdm","4.70.1"),("pillow","PIL","12.3.0"),("pypdf","pypdf","7.0.1"),("psutil","psutil","7.2.2"),("colorama","colorama","")]
need,broken,okay=[],[],[]
for pkg,mod,want in pins:
    try: got=m.version(pkg)
    except m.PackageNotFoundError: need.append(pkg);continue
    if want and got!=want: need.append(pkg);continue
    try: importlib.import_module(mod)
    except (Exception,SystemExit) as e: broken.append(pkg);continue
    okay.append(pkg)
print(json.dumps(dict(need=need,broken=broken,okay=okay)))
'@
    $r=Invoke-Snippet $vp $code @(); Must $r '读取虚拟环境'
    ConvertFrom-Json -InputObject $r.Text -ErrorAction Stop
}
function Digest([string]$file){
    $s=[IO.File]::OpenRead($file)
    try{$h=[Security.Cryptography.SHA256]::Create();try{return [BitConverter]::ToString($h.ComputeHash($s)).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()}}
    finally{$s.Dispose()}
}
function Need-Wheels([string[]]$names){
    foreach ($n in $names){
        if(!$wheelMap.ContainsKey($n)){throw "没有 $n 的离线 wheel 映射。"}
        $w=$wheelMap[$n];$f=[IO.Path]::Combine($root,'wheels',$w[0])
        if(![IO.File]::Exists($f)){throw ('缺少离线依赖文件 wheels\'+$w[0])}
        if((Digest $f) -ne $w[1]){throw ('离线依赖文件校验失败 wheels\'+$w[0])}
        $f
    }
}
function Install-LocalWheels([string[]]$names,[bool]$repair){
    if(!$names.Count){return}
    $files=@(Need-Wheels $names)
    $opts=@('-I','-B','-m','pip','--isolated','--disable-pip-version-check','--no-input','install','--no-index','--no-cache-dir','--only-binary=:all:','--no-deps')
    if($repair){$opts+='--force-reinstall'}
    Write-Host ('正在从随包文件安装 '+($names -join '、')+' …')
    $r=Run-Local $vp ($opts+$files) $engine; Must $r '离线安装 Python 依赖'
    Report '已安装' 'Python 依赖' ($names -join '、')
}
function Check-ServiceImport{
    $code=@'
from pathlib import Path
import sys
r=Path(sys.argv[1]).resolve();sys.path.insert(0,str(r))
import serve.server
assert Path(serve.server.__file__).resolve()==(r/"serve"/"server.py").resolve()
'@
    $s=Invoke-Snippet $vp $code @($engine); Must $s '验证 Basalt 服务模块'
    Report '已通过' 'Basalt 服务模块' '从本目录导入成功，未启动服务。'
}
function Check-PackageMetadata{
    $has=Run-Local $vp @('-I','-B','-m','pip','--disable-pip-version-check','--version') $engine
    if($has.Code -eq 0){
        $r=Run-Local $vp @('-I','-B','-m','pip','--isolated','--disable-pip-version-check','check') $engine
        Must $r 'pip check';Report '已通过' 'Python 依赖一致性' 'pip check 未发现缺失或冲突。'
    } else {
        $seed=Run-Local $vp @('-I','-B','-m','ensurepip','--upgrade') $engine; Must $seed '离线恢复虚拟环境 pip'
        $r=Run-Local $vp @('-I','-B','-m','pip','--isolated','--disable-pip-version-check','check') $engine; Must $r 'pip check'
        Report '已通过' 'Python 依赖一致性' '已从内置 ensurepip 恢复 pip，pip check 未发现缺失或冲突。'
    }
}
function Ensure-PythonEnv{
    if(![IO.File]::Exists([IO.Path]::Combine($engine,'serve','server.py'))){throw '缺少 basalt\serve\server.py。请先完整解压整个目录。'}
    if([IO.File]::Exists($envDir)){throw 'Env 已被同名文件占用，请检查目录。'}
    [void][IO.Directory]::CreateDirectory($envDir)
    if(([IO.File]::GetAttributes($envDir) -band [IO.FileAttributes]::ReparsePoint)){throw 'Env 是目录链接。为确保解释器和依赖确实安装在包内，请使用普通 Env 目录。'}
    [void][IO.Directory]::CreateDirectory($workTemp)
    if(([IO.File]::GetAttributes($workTemp) -band [IO.FileAttributes]::ReparsePoint)){throw 'Env\.tmp 是目录链接，请检查包内临时目录。'}
    $basePython=Ensure-BasePython
    $current=Read-Venv
    if($current){
        $state=Read-Packages
        if(!$state.need.Count -and !$state.broken.Count){
            Report '已跳过' '虚拟环境与 10 个 Python 依赖' ('现有 CPython '+$current.version+' x64 环境和依赖均可用，保留原样。')
            Check-PackageMetadata; Check-ServiceImport; return
        }
    }
    # Repair only a writable, local CPython 3.12 venv; preserve other environments.
    $gotEntry=Get-Item -LiteralPath $venv -Force -ErrorAction SilentlyContinue
    if($gotEntry -and !$gotEntry.PSIsContainer){throw 'Env\.venv 被同名文件占用，未改动该文件。'}
    $isLink=$false
    if($gotEntry){$isLink=[bool]($gotEntry.Attributes -band [IO.FileAttributes]::ReparsePoint)}
    if(!$current -or $current.minor -ne 12 -or $isLink){
        $null=@(Need-Wheels @($wheelMap.Keys))
        if([string]::IsNullOrWhiteSpace($basePython)){throw '没有找到可运行的 CPython 3.12 x64。'}
        if($gotEntry){
            $full=[IO.Path]::GetFullPath($venv)
            $backup=[IO.Path]::Combine($envDir,('.venv.backup-'+[DateTime]::Now.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)))
            if([IO.Path]::GetDirectoryName($full) -ne $envDir -or [IO.Path]::GetFileName($full) -ne '.venv' -or [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($backup)) -ne $envDir){throw '无法确认旧虚拟环境的备份位置。'}
            [IO.Directory]::Move($full,$backup)
            Report '提示' '保留原虚拟环境' ('原环境不可用、与离线 wheel 不匹配或链接到其他环境，已保留为 '+[IO.Path]::GetFileName($backup)+'。')
        }
        Write-Host '正在创建 Env\.venv …'
        $r=Run-Local $basePython @('-I','-B','-m','venv',$venv) $engine; Must $r '创建虚拟环境'
        $current=Read-Venv
        if(!$current -or $current.minor -ne 12){throw '新建的虚拟环境未通过 CPython 3.12 x64 验证。'}
        Report '已安装' 'Python 虚拟环境' ('Env\.venv，CPython '+$current.version+' x64。')
        $state=Read-Packages
    }else{
        Report '已跳过' '创建虚拟环境' ('沿用 Env\.venv，CPython '+$current.version+' x64。')
    }
    $pip=Run-Local $vp @('-I','-B','-m','pip','--disable-pip-version-check','--version') $engine
    if($pip.Code -ne 0){
        $r=Run-Local $vp @('-I','-B','-m','ensurepip','--upgrade') $engine; Must $r '使用 Python 内置 ensurepip 恢复 pip'
        Report '已安装' 'pip' '由 Python 自带的 ensurepip 离线安装。'
    }
    if($state.okay.Count){Report '已跳过' '已满足的 Python 依赖' ($state.okay -join '、')}
    if($state.need.Count){Install-LocalWheels $state.need $false; $state=Read-Packages}
    if($state.broken.Count){Install-LocalWheels $state.broken $true; $state=Read-Packages}
    if($state.need.Count -or $state.broken.Count){throw ('安装后仍不满足要求：'+(@($state.need)+@($state.broken) -join '、'))}
    Check-PackageMetadata;Check-ServiceImport
}
function Ensure-BasePython{
    if([IO.File]::Exists($privateBase)){throw 'Env\Python 已被文件占用。请保留或移走这个文件后重试。'}
    $old=Get-Item -LiteralPath $privateBase -ErrorAction SilentlyContinue -Force
    if($old -and !($old.Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-PrivateBase $privateBase)){
        Report '已跳过' '基础 Python' 'Env\Python 中的 CPython 3.12.10 x64 已就绪。'
        return (Join-Path $privateBase 'python.exe')
    }
    $pkg=[IO.Path]::Combine($root,'installers','python','python.3.12.10.nupkg')
    if(![IO.File]::Exists($pkg)){throw '缺少 installers\python\python.3.12.10.nupkg，请恢复随包的 CPython 离线文件。'}
    if((Digest $pkg) -ne '0eb85c2dfccccf1b17352de4c397f69194035b7d37149eacc16f1147d93de3b8'){throw '随包 CPython 发行文件 SHA-256 不符。请恢复原文件后重试。'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stage=[IO.Path]::Combine($envDir,('.python-setup-'+[guid]::NewGuid().ToString('N')))
    [void][IO.Directory]::CreateDirectory($stage)
    $prefix=[IO.Path]::GetFullPath($stage).TrimEnd('\')+'\'
    $zip=[IO.Compression.ZipFile]::OpenRead($pkg)
    try{
        foreach($entry in $zip.Entries){
            if(!$entry.FullName.StartsWith('tools/',[StringComparison]::Ordinal)){continue}
            $rel=$entry.FullName.Substring(6)
            if(!$rel -or $rel.EndsWith('/')){continue}
            $dst=[IO.Path]::GetFullPath([IO.Path]::Combine($stage,($rel.Replace('/','\'))))
            if(!$dst.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw ('Python 发行包中包含无效路径 '+$rel)}
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$dst,$false)
        }
    }finally{$zip.Dispose()}
    if(!(Test-PrivateBase $stage)){throw ('离线解压的 CPython 无法运行或缺少 venv/ensurepip，请检查系统运行库及此目录的执行权限。待检查目录：'+$stage)}
    if($old){
        $bak=[IO.Path]::Combine($envDir,('Python.backup-'+[DateTime]::Now.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)))
        if([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($privateBase)) -ne $envDir -or [IO.Path]::GetFileName($privateBase) -ne 'Python' -or [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($bak)) -ne $envDir){throw '无法确认原解释器的备份目录。'}
        [IO.Directory]::Move($privateBase,$bak)
        Report '提示' '保留原基础 Python' ('已保留为 Env\'+[IO.Path]::GetFileName($bak)+'。')
    }
    if([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($stage)) -ne $envDir -or [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($privateBase)) -ne $envDir){throw '无法确认基础 Python 的落盘位置。'}
    [IO.Directory]::Move($stage,$privateBase)
    Report '已安装' '基础 Python' '已将随包 CPython 3.12.10 x64 解压到 Env\Python，未注册系统 Python 或修改 PATH。'
    return (Join-Path $privateBase 'python.exe')
}
function Test-PrivateBase([string]$dir){
    $exe=[IO.Path]::Combine($dir,'python.exe')
    if(![IO.File]::Exists($exe)){return $false}
    try{
        $code=@'
import sys,struct,sysconfig,os,venv,ensurepip
assert sys.implementation.name=="cpython" and sys.version_info[:3]==(3,12,10)
assert struct.calcsize("P")==8 and sysconfig.get_platform()=="win-amd64"
assert os.path.samefile(sys.prefix,sys.argv[1]) and os.path.samefile(sys.base_prefix,sys.argv[1])
assert os.path.samefile(sys.executable,os.path.join(sys.argv[1],"python.exe"))
assert venv.EnvBuilder and ensurepip.version()
'@
        $r=Invoke-Snippet $exe $code @($dir)
        return ($r.Code -eq 0)
    }catch{return $false}
}

function Ensure-NativeRuntime {
    if (-not [Environment]::Is64BitProcess) { throw '需要 64 位 Windows PowerShell 执行原生运行库检测。' }
    $bin=Join-Path $root 'basalt\bin'
    $sys=[Environment]::SystemDirectory
    $cu=@('cudart64_13.dll','cublasLt64_13.dll','cublas64_13.dll')
    $vc=@('vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','msvcp140_atomic_wait.dll')
    $missing=@($cu | Where-Object { -not [IO.File]::Exists([IO.Path]::Combine($bin,$_)) })
    if ($missing.Count) { throw ('basalt\bin 缺少 CUDA DLL，请从原包补回：'+($missing -join '、')) }
    if (-not ('UsbBasaltLoader' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class UsbBasaltLoader {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll", ExactSpelling=true)]
    static extern bool FreeLibrary(IntPtr h);
    public static void Check(string file) {
        IntPtr h=LoadLibraryExW(file,IntPtr.Zero,0x00000100u | 0x00000800u);
        if(h==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        FreeLibrary(h);
    }
}
"@ -ErrorAction Stop
    }
    function Test-UsbVC {
        $issues=@();$versions=@();$localIssues=@()
        foreach ($name in $vc) {
            $local=[IO.Path]::Combine($bin,$name)
            $isLocal=[IO.File]::Exists($local)
            $f=if ($isLocal){$local}else{[IO.Path]::Combine($sys,$name)}
            if (-not [IO.File]::Exists($f)) {$issues+=($name+' 缺失');continue}
            try {
                $fi=[Diagnostics.FileVersionInfo]::GetVersionInfo($f)
                $v=[version]::new($fi.FileMajorPart,$fi.FileMinorPart,$fi.FileBuildPart,$fi.FilePrivatePart)
                [UsbBasaltLoader]::Check($f)
                if ($v -lt [version]'14.44.0.0') { throw ('版本 '+$v+' 低于该发布包所用的 14.44 系列') }
                $versions+=($v.ToString())
            } catch {
                $why=$name+'：'+$_.Exception.GetBaseException().Message
                $issues+=$why; if($isLocal){$localIssues+=$why}
            }
        }
        return [pscustomobject]@{Issues=@($issues);LocalIssues=@($localIssues);Versions=@($versions|Select-Object -Unique)}
    }
    $status=Test-UsbVC
    if($status.Issues.Count -eq 0) {
        Report '已跳过' 'VC++ x64 运行库' ('4 个所需 DLL 均可加载，版本 '+($status.Versions -join '、')+'。')
    } else {
        if($status.LocalIssues.Count){throw ('引擎目录内的 VC++ DLL 会优先于系统 DLL 加载。请核对文件：'+($status.LocalIssues -join '、'))}
        $key=Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64' -ErrorAction SilentlyContinue
        $installedVersion=$null
        if($key -and $key.Installed -eq 1 -and $key.Version){try{$installedVersion=[version](([string]$key.Version).TrimStart('v','V'))}catch{}}
        $bundled=[version]'14.44.35211.0'
        if($installedVersion -and $installedVersion -gt $bundled) {
            throw ('已安装较新版 VC++ x64 '+$installedVersion+'，但运行库检查失败：'+($status.Issues -join '、')+'。请在系统“已安装的应用”中修复该版本，脚本不会降级。')
        }
        $installer=Join-Path $root 'installers\vc_redist.x64.exe'
        if(-not [IO.File]::Exists($installer)){throw ('缺少 VC++ x64 离线安装程序：'+$installer)}
        $hasher=[Security.Cryptography.SHA256]::Create()
        try{$fs=[IO.File]::OpenRead($installer);try{$digest=[BitConverter]::ToString($hasher.ComputeHash($fs)).Replace('-','')}finally{$fs.Dispose()}}finally{$hasher.Dispose()}
        if($digest -ne 'cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b'){throw '随包 VC++ x64 安装程序 SHA-256 不符，已停止执行，请从原包恢复该文件。'}
        $mode=if($installedVersion -and $installedVersion -eq $bundled){'/repair'}else{'/install'}
        $si=@{FilePath=$installer;ArgumentList=($mode+' /quiet /norestart');Wait=$true;PassThru=$true;WindowStyle='Hidden';ErrorAction='Stop'}
        $principal=New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
        if(-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){
            Report '提示' 'VC++ x64 运行库' '检测到缺项或损坏。仅安装此系统运行库需要管理员授权，请确认 Windows 的 UAC 提示。'
            $si.Verb='RunAs'
        }
        try{$process=Start-Process @si;$rc=$process.ExitCode;$process.Dispose()}catch{throw ('VC++ 安装未完成：'+$_.Exception.GetBaseException().Message)}
        if($rc -notin @(0,3010,1641,1638,-2147023258,-2147021886)){throw ('VC++ 安装程序返回 '+$rc+'，请检查管理员权限和系统安装状态。')}
        $status=Test-UsbVC
        if($rc -in @(3010,1641,-2147021886)){
            Report '提示' 'Windows 需要重启' 'VC++ 安装程序要求重启。请在本次安装结束后重启电脑，再次运行此 BAT 验证。'
            if($status.Issues.Count){Report '提示' 'VC++ 与 CUDA 加载待验证' ('重启后重试：'+($status.Issues -join '、'));return}
        }
        if($status.Issues.Count){throw ('VC++ 安装程序返回 '+$rc+'，但仍有无法加载的 DLL：'+($status.Issues -join '、')+'。请修复已安装的 VC++ x64 运行库。')}
        if($rc -in @(1638,-2147023258)){Report '已跳过' 'VC++ x64 运行库' '系统已有其他兼容版本，所需 DLL 复检通过。'}
        else{Report '已安装' 'VC++ x64 运行库' ('安装或修复完成，已加载验证 4 个 DLL。版本 '+($status.Versions -join '、')+'。')}
    }
    foreach($n in $cu){try{[UsbBasaltLoader]::Check([IO.Path]::Combine($bin,$n))}catch{throw ($n+' 加载失败：'+$_.Exception.GetBaseException().Message+'。请检查 CUDA DLL 是否完整，并确认目标电脑已安装兼容的 NVIDIA 驱动。')}}
    Report '已通过' 'CUDA 运行库' '已从 basalt\bin 成功加载 cudart、cuBLASLt 和 cuBLAS 三个 x64 DLL。'
    if(-not [IO.File]::Exists([IO.Path]::Combine($sys,'nvcuda.dll'))){Report '提示' 'NVIDIA 显卡驱动' '系统中未找到 nvcuda.dll。推理前请安装与显卡兼容的 R580 或更新驱动。'}
}
$wheelMap=@{
    'colorama'=@('colorama-0.4.6-py2.py3-none-any.whl','4f1d9991f5acc0ca119f9d443620b77f9d6b33703e51011c16baf57afb285fc6')
    'jinja2'=@('jinja2-3.1.6-py3-none-any.whl','85ece4451f492d0c13c5dd7c13a64681a86afae63a5f347908daf103ce6d2f67')
    'markupsafe'=@('markupsafe-3.0.3-cp312-cp312-win_amd64.whl','26a5784ded40c9e318cfc2bdb30fe164bdb8665ded9cd64d500a34fb42067b1c')
    'numpy'=@('numpy-2.5.3-cp312-cp312-win_amd64.whl','0a59a421a32580a009e8a1751345bf829631b990dc1794b80514ab722b435def')
    'pillow'=@('pillow-12.3.0-cp312-cp312-win_amd64.whl','a2b55dd6b2a4c4b7d87ffa56bdb33fdc5fdb9a462173861a7bc097f17d91cb09')
    'psutil'=@('psutil-7.2.2-cp37-abi3-win_amd64.whl','eb7e81434c8d223ec4a219b5fc1c47d0417b12be7ea866e24fb5ad6e84b3d988')
    'pypdf'=@('pypdf-7.0.1-py3-none-any.whl','6131b764b046282357037309e7ef2a1b7679d4a5c53eed3db2bfbf7c673ddc2b')
    'pyyaml'=@('pyyaml-6.0.3-cp312-cp312-win_amd64.whl','5fcd34e47f6e0b794d17de1b4ff496c00986e1c83f7ab2fb8fcfe9616ff7477b')
    'regex'=@('regex-2026.9.10-cp312-cp312-win_amd64.whl','4db7d00c4afbfbb55b8e17b1e371da11418ea9389b030acec63c1fa4c7ad4b86')
    'tqdm'=@('tqdm-4.70.1-py3-none-any.whl','c293e525e6fef9c20e8728fd4612df02a0aa31bb5fe91ecd93e123b1b7bffa73')
}
Write-Host 'Basalt 离线环境安装' -ForegroundColor Cyan
Write-Host ('安装位置  '+$root)
$lock=$null;$entered=$false
try{
    if(![Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){throw '本离线包适用于 Windows x64。'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$id=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant()))).Replace('-','')} finally{$sha.Dispose()}
    $lock=New-Object Threading.Mutex($false,('Local\QwenBasaltOffline_'+$id))
    try{$entered=$lock.WaitOne(0)}catch [Threading.AbandonedMutexException]{$entered=$true}
    if(!$entered){throw '已有安装程序在处理这个目录，请等待上个窗口结束。'}
    $exe=[IO.Path]::Combine($engine,'bin','basalt.exe');$nativeOK=$false
    try{
        if(![IO.File]::Exists($exe)){throw '未找到 basalt\bin\basalt.exe，请先将整个包完整解压到同一个可写目录。'}
        Ensure-NativeRuntime
        if(!@($script:rows|Where-Object Item -eq 'VC++ 与 CUDA 加载待验证').Count){
            $ver=Run-Local $exe @('--version') ([IO.Path]::GetDirectoryName($exe));Must $ver '检查 Basalt 版本'
            if ($ver.Text.Trim() -notmatch '^v?0\.7\.1$'){throw ('此离线包适用于 v0.7.1，实际为 '+$ver.Text)}
            Report '已通过' 'Basalt 版本' $ver.Text.Trim()
        }
    }catch{Report '失败' 'Basalt 与原生运行库' $_.Exception.Message}
    try{Ensure-PythonEnv}catch{Report '失败' 'Python 环境' $_.Exception.Message}
}catch{Report '失败' '安装程序' $_.Exception.Message}
finally{if($lock){if($entered){$lock.ReleaseMutex()};$lock.Dispose()}}
Write-Host ''
Write-Host '========== 安装结果 ==========' -ForegroundColor Cyan
foreach($r in $script:rows){ Write-Host ('[{0}] {1}  {2}' -f $r.State,$r.Item,$r.Detail) }
$errors=@($script:rows|Where-Object State -eq '失败').Count
$needsReboot=@($script:rows|Where-Object {$_.Item -eq 'Windows 需要重启'}).Count
if($errors){Write-Host ('有 '+$errors+' 项失败。请按上方信息处理后再次运行，已完成的项目会跳过。') -ForegroundColor Red}
elseif($needsReboot){Write-Host '安装程序要求重启。重启 Windows 后再次运行本脚本，完成最终验证。' -ForegroundColor Yellow}
else{Write-Host '环境已就绪。安装程序没有启动模型服务。' -ForegroundColor Green}
Write-Host '按任意键退出。'
if($errors){exit 1}
if($needsReboot){exit 3010}
exit 0
