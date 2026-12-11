@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "BASALT_CHECK_SELF=%~f0"
set "PSModulePath=%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
set "BASALT_CHECK_HINT=%~1"
set "BASALT_CHECK_PY=%~2"
set "BASALT_CHECK_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "BASALT_CHECK_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%BASALT_CHECK_PS%" goto :missingps
"%BASALT_CHECK_PS%" -NoProfile -NonInteractive -Command "try { [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); $t=[IO.File]::ReadAllLines($env:BASALT_CHECK_SELF,[Text.Encoding]::UTF8); $i=[Array]::IndexOf($t,'#--BEGIN-BASALT-CHECK--'); if($i -lt 0){throw 'Missing script section'}; & ([ScriptBlock]::Create([string]::Join([Environment]::NewLine,$t[($i+1)..($t.Length-1)]))); exit $LASTEXITCODE } catch { Write-Host ('Environment checker error: ' + $_.Exception.Message); Write-Host 'Press any key to exit.'; exit 2 }"
set "BASALT_CHECK_RC=%ERRORLEVEL%"
goto :finish
:missingps
echo Windows PowerShell 5.1 is required. Press any key to exit.
set "BASALT_CHECK_RC=2"
:finish
pause >nul
exit /b %BASALT_CHECK_RC%
#--BEGIN-BASALT-CHECK--
$ErrorActionPreference = 'Stop'
$base = [IO.Path]::GetDirectoryName($env:BASALT_CHECK_SELF)
$engineHint = $env:BASALT_CHECK_HINT
$pythonOverride = $env:BASALT_CHECK_PY
$script:engineExe=$null
$script:engineRoot=$null
$script:allResults = New-Object 'System.Collections.Generic.List[object]'
$script:stageName = ''
function Section([string]$label) {
    $script:stageName = $label
    Write-Host ''
    Write-Host ('=== {0} ===' -f $label) -ForegroundColor Cyan
}
function Result([string]$level,[string]$name,[string]$detail,[string]$fix='') {
    $labels = @{OK='通过';FAIL='缺失或异常';WARN='需留意';INFO='提示'}
    $colors = @{OK='Green';FAIL='Red';WARN='Yellow';INFO='Gray'}
    if (-not $labels.ContainsKey($level)) { throw ('无法识别的检查状态 ' + $level) }
    $null=$script:allResults.Add([pscustomobject]@{Stage=$script:stageName;Level=$level;Name=$name;Detail=$detail;Fix=$fix})
    Write-Host ('[{0}] {1}  {2}' -f $labels[$level],$name,$detail) -ForegroundColor $colors[$level]
    if ($level -eq "INFO" -and $fix) {Write-Host ("  " + $fix)}
}
function Run-CheckExe([string]$exe,[string]$argString,[string]$workDir,[int]$timeoutSec=20) {
    $p = New-Object Diagnostics.Process
    try {
        $p.StartInfo.FileName=$exe
        $p.StartInfo.Arguments=$argString
        $p.StartInfo.WorkingDirectory=$workDir
        $p.StartInfo.UseShellExecute=$false
        $p.StartInfo.CreateNoWindow=$true
        $p.StartInfo.RedirectStandardOutput=$true
        $p.StartInfo.RedirectStandardError=$true
        $p.StartInfo.EnvironmentVariables['PYTHONDONTWRITEBYTECODE']='1'
        $p.StartInfo.EnvironmentVariables['PIP_DISABLE_PIP_VERSION_CHECK']='1'
        $p.StartInfo.EnvironmentVariables['PIP_NO_INDEX']='1'
        $p.StartInfo.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
        $p.StartInfo.StandardOutputEncoding=[Text.Encoding]::UTF8
        $p.StartInfo.StandardErrorEncoding=[Text.Encoding]::UTF8
        $null=$p.Start()
        $out=$p.StandardOutput.ReadToEndAsync()
        $err=$p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($timeoutSec*1000)) {
            try { $p.Kill() } catch {}
            return [pscustomobject]@{Code=-999;Text="检查超过 $timeoutSec 秒，已停止此次探测。"}
        }
        if (-not ($out.Wait(3000) -and $err.Wait(3000))) {
            return [pscustomobject]@{Code=-998;Text='未能在时限内读取检查程序的输出。'}
        }
        return [pscustomobject]@{Code=$p.ExitCode;Text=(($out.Result+[Environment]::NewLine+$err.Result).Trim())}
    } catch { return [pscustomobject]@{Code=-997;Text=$_.Exception.Message} }
    finally { $p.Dispose() }
}

function Find-BasaltEngine {
    $script:engineExe=$null
    $script:engineRoot=$null
    function Resolve-BasaltCandidate([string]$candidate,[bool]$manual) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { return }
        try {
            $value=[Environment]::ExpandEnvironmentVariables($candidate.Trim().Trim([char]34))
            if (-not $manual -and ($value -match '^[\\/]{2}' -or $value -notmatch '^[A-Za-z]:[\\/]')) { return }
            if ($manual -and -not [IO.Path]::IsPathRooted($value)) {
                $cwd=Get-Location
                if ($cwd.Provider.Name -ne 'FileSystem') { return }
                $value=[IO.Path]::Combine($cwd.ProviderPath,$value)
            }
            $value=[IO.Path]::GetFullPath($value)
            if (-not $manual) {
                $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($value))
                if ($drive.DriveType -eq 'Network') { return }
            }
            if ([IO.File]::Exists($value)) {
                if ([IO.Path]::GetFileName($value) -ne 'basalt.exe') { return }
                $paths=@($value)
            } elseif ([IO.Directory]::Exists($value)) {
                $paths=@('bin\basalt.exe','basalt.exe','runtime\bin\basalt.exe','basalt\bin\basalt.exe','basalt\runtime\bin\basalt.exe' | ForEach-Object { [IO.Path]::Combine($value,$_) })
            } else { return }
            foreach ($p in $paths) {
                if (-not [IO.File]::Exists($p)) { continue }
                $bin=[IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($p))
                $homeDir=$bin
                if ($bin.Name -eq 'bin' -and $null -ne $bin.Parent) { $homeDir=$bin.Parent }
                # A flat installation may include serve beside the executable.
                if ([IO.Directory]::Exists([IO.Path]::Combine($bin.FullName,'serve'))) { $homeDir=$bin }
                return [pscustomobject]@{Exe=$p;Root=$homeDir.FullName}
            }
        } catch { return }
    }
    function Set-BasaltCandidate($found) {
        $script:engineExe=$found.Exe
        $script:engineRoot=$found.Root
        Result OK '本次检测的 Basalt 引擎目录' $found.Root ''
    }
    $tip='可将引擎目录或 basalt.exe 的完整路径作为此 BAT 的参数重新运行，也可以设置 BASALT_HOME。'
    if (-not [string]::IsNullOrWhiteSpace($engineHint)) {
        $found=Resolve-BasaltCandidate $engineHint $true
        if ($null -ne $found) { Set-BasaltCandidate $found; return }
        Result WARN 'Basalt 引擎位置' ("手工指定的位置未找到可访问的 basalt.exe：{0}。仍会继续检测系统环境。" -f $engineHint) $tip
        return
    }
    if ([IO.Path]::GetFileName($base) -eq 'Scripts') {
        $near=[IO.Path]::Combine([IO.Path]::GetDirectoryName($base),'basalt')
        if ([IO.File]::Exists([IO.Path]::Combine($near,'bin','basalt.exe'))) {
            $found=Resolve-BasaltCandidate $near $true
            if($found){Set-BasaltCandidate $found; return}
        }
    }
    foreach ($variable in @('BASALT_HOME','BASALT_ROOT')) {
        $value=[Environment]::GetEnvironmentVariable($variable)
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        $found=Resolve-BasaltCandidate $value $false
        if ($null -ne $found) { Set-BasaltCandidate $found; return }
        Result WARN 'Basalt 环境变量' ("{0} 未指向可访问的本地 Basalt 引擎，继续查找。" -f $variable) $tip
    }
    try {
        foreach ($proc in @(Get-Process -Name 'basalt' -ErrorAction SilentlyContinue | Sort-Object Id)) {
            try {
                $found=Resolve-BasaltCandidate $proc.Path $false
                if ($null -ne $found) { Set-BasaltCandidate $found; return }
            } catch {}
        }
    } catch {}
    try {
        foreach ($cmd in @(Get-Command -Name 'basalt.exe' -CommandType Application -All -ErrorAction SilentlyContinue)) {
            $found=Resolve-BasaltCandidate $cmd.Source $false
            if ($null -ne $found) { Set-BasaltCandidate $found; return }
        }
    } catch {}
    $usual=New-Object 'System.Collections.Generic.List[string]'
    foreach ($pf in @($env:ProgramFiles,$env:ProgramW6432)) {
        if ($pf) { [void]$usual.Add([IO.Path]::Combine($pf,'Basalt')) }
    }
    if ($env:LOCALAPPDATA) {
        [void]$usual.Add([IO.Path]::Combine($env:LOCALAPPDATA,'Programs\Basalt'))
        [void]$usual.Add([IO.Path]::Combine($env:LOCALAPPDATA,'Basalt'))
    }
    try {
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            if ($d.DriveType -eq 'Fixed' -and $d.IsReady) {
                [void]$usual.Add([IO.Path]::Combine($d.RootDirectory.FullName,'LocalModels\Engines\Basalt\runtime'))
            }
        }
    } catch {}
    foreach ($dir in @($usual | Select-Object -Unique)) {
        $found=Resolve-BasaltCandidate $dir $false
        if ($null -ne $found) { Set-BasaltCandidate $found; return }
    }
    Result INFO 'Basalt 引擎位置' '未自动定位到 basalt.exe，系统环境检测将继续。' $tip
}
function Check-Native {
    $bin = if ($engineExe -and [IO.File]::Exists($engineExe)) { [IO.Path]::GetDirectoryName($engineExe) } else { $null }
    $sys = [Environment]::SystemDirectory
    $vcFix = '安装或修复 Microsoft Visual C++ 2015–2022（或更新兼容版本）x64 运行库。'
    $searchDirs = New-Object 'Collections.Generic.List[string]'
    $hintDirs = New-Object 'Collections.Generic.List[string]'
    function Add-NativePath ($list,[string]$value) {
        if ([string]::IsNullOrWhiteSpace($value)) { return }
        $d = [Environment]::ExpandEnvironmentVariables($value.Trim().Trim('"'))
        if ($d -notmatch '^[A-Za-z]:[\\/]') { return }
        try {
            $d = [IO.Path]::GetFullPath($d).TrimEnd('\')
            if ($d -notin $list -and [IO.Directory]::Exists($d)) { [void]$list.Add($d) }
        } catch {}
    }
    function Find-NativeFile ($dirs,[string]$file) {
        foreach ($d in $dirs) {
            $f = [IO.Path]::Combine($d,$file)
            if ([IO.File]::Exists($f)) { return $f }
        }
    }
    Add-NativePath $searchDirs $bin
    Add-NativePath $searchDirs $sys
    foreach ($d in ($env:Path -split ';')) { Add-NativePath $searchDirs $d }
    $toolkitRoots = @((Get-ChildItem Env: -ErrorAction SilentlyContinue | Where-Object Name -match '^CUDA_PATH($|_V[0-9])' | ForEach-Object Value))
    $tk = Join-Path $env:ProgramFiles 'NVIDIA GPU Computing Toolkit\CUDA'
    if ([IO.Directory]::Exists($tk)) { $toolkitRoots += @(Get-ChildItem -LiteralPath $tk -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName) }
    foreach ($d in $toolkitRoots) {
        if ($d -and $d -match '^[A-Za-z]:[\\/]') {
            foreach ($s in @('bin\x64','bin')) { Add-NativePath $hintDirs ([IO.Path]::Combine($d,$s)) }
        }
    }
    $driverFix = '确认启用兼容的 NVIDIA 显卡，并检查驱动是否安装正常。此版本要求 R580 或更新分支。'
    $arch = [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE','Machine')
    if (-not $arch) { $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE } }
    $buildNo = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).CurrentBuildNumber
    if ($arch -ne 'AMD64' -or [int]$buildNo -lt 18362) {
        Result 'FAIL' 'Windows 系统' ("原生架构 {0}，系统内部版本 {1}。" -f $arch,$buildNo) '此版本需 Windows 10 1903 或更新版本的 x64 系统。'
    } else { Result 'OK' 'Windows 系统' ("Windows x64，内部版本 {0}。" -f $buildNo) '' }
    if (-not [Environment]::Is64BitProcess) {
        Result 'WARN' '原生组件检测' '检测进程为 32 位，无法在本进程中验证 64 位 DLL。' '用 64 位 Windows PowerShell 重新运行本脚本。'
        return
    }
    $apiOK = $false
    try {
        if (-not ('BasaltMachineNative' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class BasaltMachineNative {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, uint flags);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] private static extern uint GetModuleFileNameW(IntPtr h, StringBuilder file, int size);
  [DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr handle);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr AddDllDirectory(string dir);
  [DllImport("kernel32.dll")] public static extern bool RemoveDllDirectory(IntPtr cookie);
  [DllImport("kernel32.dll", ExactSpelling=true)] private static extern IntPtr GetProcAddress(IntPtr h, string name);
  [UnmanagedFunctionPointer(CallingConvention.Winapi)] private delegate int OutInt(out int value);
  public static int RuntimeQuery(IntPtr h, string proc, out int value) {
      IntPtr addr=GetProcAddress(h,proc);
      if (addr==IntPtr.Zero) throw new EntryPointNotFoundException(proc);
      return ((OutInt)Marshal.GetDelegateForFunctionPointer(addr,typeof(OutInt)))(out value);
  }
  public static IntPtr Open(string path) {
    IntPtr h = LoadLibraryExW(path,IntPtr.Zero,0x00000100u | 0x00000400u | 0x00000800u);
    if (h==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    try {
      StringBuilder file=new StringBuilder(32768);
      if (GetModuleFileNameW(h,file,file.Capacity)==0 || !String.Equals(System.IO.Path.GetFullPath(path),System.IO.Path.GetFullPath(file.ToString()),StringComparison.OrdinalIgnoreCase))
        throw new InvalidOperationException("DLL path mismatch: "+file.ToString());
      return h;
    } catch { FreeLibrary(h); throw; }
  }
  [DllImport("nvcuda.dll", ExactSpelling=true)] public static extern int cuInit(uint flags);
  [DllImport("nvcuda.dll", ExactSpelling=true)] public static extern int cuDriverGetVersion(out int version);
  [DllImport("nvcuda.dll", ExactSpelling=true)] public static extern int cuDeviceGetCount(out int count);
  [DllImport("nvcuda.dll", ExactSpelling=true)] public static extern int cuDeviceGet(out int dev,int index);
  [DllImport("nvcuda.dll", ExactSpelling=true)] public static extern int cuDeviceComputeCapability(out int maj,out int min,int dev);
  [DllImport("nvcuda.dll", ExactSpelling=true, CharSet=CharSet.Ansi)] public static extern int cuDeviceGetName(StringBuilder name,int max,int dev);
}
"@ -ErrorAction Stop
        }
        $apiOK = $true
    } catch { Result 'WARN' '原生接口探测' ('无法初始化 Windows DLL 探测器。' + $_.Exception.GetBaseException().Message) '检查 Windows PowerShell / .NET 是否允许运行 Add-Type。' }
    $cookies = @(); $handles = @()
    try {
    if ($apiOK) {
        foreach ($d in $searchDirs) {
            if ($d -ieq $sys) {continue}
            try {
                $cookie = [BasaltMachineNative]::AddDllDirectory($d)
                if ($cookie -ne [IntPtr]::Zero) { $cookies += $cookie }
            } catch {}
        }
    }
    $vcKey = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64' -ErrorAction SilentlyContinue
    $bad = @(); $vcUsed = @(); $svcOK = $true
    foreach ($n in @('vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','msvcp140_atomic_wait.dll')) {
        $f = Find-NativeFile $searchDirs $n
        if (-not $f) { $bad += "$n (在可用搜索路径未找到)"; continue }
        if ($apiOK) {
            try { $handles += [BasaltMachineNative]::Open($f); $vcUsed += [IO.Path]::GetDirectoryName($f) }
            catch { $bad += "$f ($($_.Exception.GetBaseException().Message))" }
        }
    }
    if ($bad.Count) {
        $svcOK=$false; Result 'FAIL' 'VC++ x64 运行库' ($bad -join '；') $vcFix
    } elseif ($apiOK) {
        $vcDesc = if ($vcKey -and $vcKey.Installed -eq 1) { "已注册 $($vcKey.Version)" } else { '未发现系统安装注册信息' }
        Result 'OK' 'VC++ x64 运行库' ("4 个所需 DLL 均可加载，来源 " + (($vcUsed | Select-Object -Unique) -join '、') + "。$vcDesc。") ''
    } else { Result 'WARN' 'VC++ x64 运行库' '4 个 DLL 均存在，未能验证加载。' $vcFix }

    $smi = Join-Path $sys 'nvidia-smi.exe'
    if (-not (Test-Path -LiteralPath $smi -PathType Leaf)) {
        $smi = Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'
    }
    if (Test-Path -LiteralPath $smi -PathType Leaf) {
        $r = Run-CheckExe $smi '--query-gpu=driver_version --format=csv,noheader,nounits' $sys 12
        $v = [regex]::Match([string]$r.Text,'(?m)^\s*(\d+)\.(\d+)\s*$')
        if ($r.Code -eq 0 -and $v.Success) {
            $driverText = $v.Value.Trim()
            if ([int]$v.Groups[1].Value -ge 580) { Result 'OK' 'NVIDIA 驱动分支' ("驱动 $driverText，满足 R580 或更新分支。") '' }
            else { Result 'FAIL' 'NVIDIA 驱动分支' ("驱动 $driverText，低于 R580。") $driverFix }
        } else { Result 'WARN' 'NVIDIA 驱动分支' 'nvidia-smi 未返回可识别的版本。' '在 NVIDIA 控制面板中核对驱动版本，再查看下方 CUDA 驱动检查。' }
    } else { Result 'WARN' 'NVIDIA 驱动分支' '未找到 nvidia-smi，无法读取驱动分支号。' '可在 NVIDIA 控制面板核对驱动版本，并查看下方 CUDA 驱动检查。' }

    $nvFile = Join-Path $sys 'nvcuda.dll'
    if (-not (Test-Path -LiteralPath $nvFile -PathType Leaf)) {
        Result 'FAIL' 'CUDA 驱动与显卡' '系统缺少 NVIDIA 驱动的 nvcuda.dll。' $driverFix
    } elseif ($apiOK) {
        $nvHandle = [IntPtr]::Zero
        try {
            $nvHandle = [BasaltMachineNative]::Open($nvFile)
            $rc = [BasaltMachineNative]::cuInit(0)
            if ($rc -ne 0) { throw "CUDA 驱动初始化失败，返回码 $rc。" }
            $driverVer = 0
            $rc = [BasaltMachineNative]::cuDriverGetVersion([ref]$driverVer)
            if ($rc -ne 0) { throw "无法读取 CUDA 驱动接口版本，返回码 $rc。" }
            $verText = '{0}.{1}' -f ([int][math]::Floor($driverVer/1000)),([int][math]::Floor(($driverVer%1000)/10))
            if ($driverVer -lt 13000) { Result 'FAIL' 'CUDA 驱动接口' ("驱动接口仅支持 CUDA $verText。") $driverFix }
            else { Result 'OK' 'CUDA 驱动接口' ("CUDA 驱动初始化成功，接口版本 $verText。") '' }
            $count = 0; $rc = [BasaltMachineNative]::cuDeviceGetCount([ref]$count)
            if ($rc -ne 0 -or $count -lt 1) { throw "CUDA 可用设备数 $count，返回码 $rc。" }
            $cards=@(); $valid=@(); $unknown=$false
            for ($i=0;$i -lt $count;$i++) {
                $dev=0; $maj=0; $min=0
                if ([BasaltMachineNative]::cuDeviceGet([ref]$dev,$i) -ne 0 -or [BasaltMachineNative]::cuDeviceComputeCapability([ref]$maj,[ref]$min,$dev) -ne 0) {
                    $cards += "GPU $i 架构未知"; $unknown=$true; continue
                }
                $nm=New-Object Text.StringBuilder 256
                [void][BasaltMachineNative]::cuDeviceGetName($nm,$nm.Capacity,$dev)
                $cards += ("GPU {0} {1}，计算能力 {2}.{3}" -f $i,$nm.ToString(),$maj,$min)
                if ($maj -eq 12 -and $min -eq 0) { $valid += $i }
            }
            if ($valid.Count) { Result 'OK' 'Basalt 兼容显卡' (($cards -join '；') + '。支持的 CUDA 设备编号 ' + ($valid -join ', ') + '。') '' }
            elseif ($unknown) { Result 'WARN' 'Basalt 兼容显卡' ($cards -join '；') '核对主卡计算能力是否为 12.0 (sm_120)。' }
            else { Result 'FAIL' 'Basalt 兼容显卡' ($cards -join '；') 'Windows x64 Basalt v0.7.1需要计算能力 12.0 的主卡，例如 RTX 5070 Ti 或 5080。' }
        } catch {
            Result 'FAIL' 'CUDA 驱动与显卡' ($_.Exception.GetBaseException().Message) ($driverFix + ' 检查 CUDA_VISIBLE_DEVICES 是否隐藏了显卡。')
        } finally { if ($nvHandle -ne [IntPtr]::Zero) { [void][BasaltMachineNative]::FreeLibrary($nvHandle) } }
    } else { Result 'WARN' 'CUDA 驱动与显卡' '已发现驱动 DLL，未能实测 CUDA 设备的计算能力。' '核对主卡计算能力是否为 12.0 (sm_120)。' }
    $cudaOK=$true
    foreach ($n in @('cudart64_13.dll','cublasLt64_13.dll','cublas64_13.dll')) {
        $f = Find-NativeFile $searchDirs $n
        $fix = if ($n -eq 'cudart64_13.dll') { '配置 NVIDIA CUDA 13.x x64 Runtime，使其 DLL 位于 Basalt 程序同目录或启动进程的 PATH。' } else { '配置 NVIDIA cuBLAS 13.x x64，使其 DLL 位于 Basalt 程序同目录或启动进程的 PATH。' }
        if (-not $f) {
            $cudaOK=$false
            $hint = Find-NativeFile $hintDirs $n
            $missingLevel=if ($bin) {'FAIL'} else {'WARN'}
            if ($hint) { Result $missingLevel $n ("找到 $hint，但其目录不在本次可用 DLL 搜索路径中。") ("将 " + [IO.Path]::GetDirectoryName($hint) + ' 加入启动 Basalt 时使用的 PATH，再重新检测。') }
            else { Result $missingLevel $n '在可用搜索路径未找到。未指定的引擎可能有自己的 DLL 目录。' $fix }
            continue
        }
        if ($apiOK) {
            try { $h = [BasaltMachineNative]::Open($f); $handles += $h; Result 'OK' $n ("x64 DLL 加载成功。$f") '' }
            catch { $cudaOK=$false; Result 'FAIL' $n ("$f 加载失败。" + $_.Exception.GetBaseException().Message) ($fix + ' 检查是否为 x64 版本及其 DLL 依赖。'); continue }
            if ($n -eq 'cudart64_13.dll') {
                try {
                    $runtimeVer=0; $deviceCount=0
                    $rc=[BasaltMachineNative]::RuntimeQuery($h,'cudaRuntimeGetVersion',[ref]$runtimeVer)
                    if ($rc -ne 0) { throw "cudaRuntimeGetVersion 返回码 $rc。" }
                    $rc=[BasaltMachineNative]::RuntimeQuery($h,'cudaGetDeviceCount',[ref]$deviceCount)
                    if ($rc -ne 0 -or $deviceCount -le 0) { throw "cudaGetDeviceCount 返回码 $rc，设备数 $deviceCount。" }
                    $vtext=('{0}.{1}' -f ([int][math]::Floor($runtimeVer/1000)),([int][math]::Floor(($runtimeVer%1000)/10)))
                    Result 'OK' 'CUDA Runtime 访问显卡' ("运行库 $vtext 成功枚举 $deviceCount 张显卡。") ''
                } catch { $cudaOK=$false; Result 'FAIL' 'CUDA Runtime 访问显卡' $_.Exception.GetBaseException().Message $driverFix }
            }
        } else { Result 'WARN' $n ("已找到 $f，未能验证加载。") $fix }
    }
    if (-not $bin) { Result 'INFO' 'Basalt 程序' '未定位到已安装的引擎，跳过版本检查。独立的系统和运行库检查已执行。' '' }
    elseif (-not $svcOK -or -not $cudaOK) { Result 'INFO' 'Basalt 版本' '有依赖未就绪，已跳过版本命令。' '' }
    else {
        $r = Run-CheckExe $engineExe '--version' $bin 15
        if ($r.Code -eq 0 -and $r.Text -match '(?m)^\s*v?0\.7\.1\s*$') { Result 'OK' 'Basalt 版本' ("v0.7.1，$engineExe") '' }
        elseif ($r.Code -eq 0) { Result 'WARN' 'Basalt 版本' ("已找到 $engineExe；版本输出 " + ([string]$r.Text).Trim()) '这些环境要求针对 v0.7.1，其他版本请以其平台说明为准。' }
        else { Result 'FAIL' 'Basalt 版本' ("退出码 $($r.Code)。" + ([string]$r.Text).Trim()) '检查所选引擎是否能运行，以及所用运行库版本是否兼容。' }
    }
    } finally {
        for ($i=$handles.Count-1;$i -ge 0;$i--) { [void][BasaltMachineNative]::FreeLibrary($handles[$i]) }
        for ($i=$cookies.Count-1;$i -ge 0;$i--) { [void][BasaltMachineNative]::RemoveDllDirectory($cookies[$i]) }
    }
}
function Check-Python {
    $work = [Environment]::SystemDirectory
    function Run-Py ($exe,$prefix,$src,$dir,$timeout,$flags) {
        $b64=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($src))
        $a=($prefix+' '+$flags+' -c "import base64;exec(base64.b64decode('''+$b64+'''))"').Trim()
        Run-CheckExe $exe $a $dir $timeout
    }
    $verProbe='import json,platform,struct,sys,sysconfig; print(json.dumps(dict(version=platform.python_version(), major=sys.version_info[0], minor=sys.version_info[1], bits=8*struct.calcsize("P"), impl=sys.implementation.name, plat=sysconfig.get_platform(), path=sys.executable,base_prefix=sys.base_prefix)))'
    $cand=New-Object 'System.Collections.Generic.List[object]'
    $seen=@{}
    function Add-Py ($f,$why,$pre='',$primary=$false){
        if(!$f -or $seen.ContainsKey($f) -or !(Test-Path -LiteralPath $f -PathType Leaf)){return}
        if($f -match '(?i)[\\/]Microsoft[\\/]WindowsApps[\\/]'){return}
        $seen[$f]=$true; $cand.Add([pscustomobject]@{File=$f;Label=$why;Prefix=$pre;Primary=$primary})
    }
    $override = ![string]::IsNullOrWhiteSpace($pythonOverride)
    $isBundle=$false
    if($engineRoot){
        $bundleParent=[IO.Path]::GetDirectoryName($engineRoot)
        if($bundleParent){
            $isBundle=[IO.File]::Exists([IO.Path]::Combine($bundleParent,'Scripts','离线安装环境.bat')) -and ([IO.Path]::GetFileName($engineRoot) -eq 'basalt')
        }
    }
    if($isBundle -and !$override){
        $privateBase=[IO.Path]::Combine($bundleParent,'Env','Python','python.exe')
        $privateVenv=[IO.Path]::Combine($bundleParent,'Env','.venv','Scripts','python.exe')
        if(![IO.File]::Exists($privateBase) -or ![IO.File]::Exists($privateVenv)){
            Result 'FAIL' '包内 Python 环境' '未找到完整的 Env\Python 和 Env\.venv。' '请双击 Scripts\离线安装环境.bat，完成后重新检测。'
            return
        }
        Add-Py $privateVenv '本包启动脚本使用的虚拟环境' '' $true
    }elseif($override){
        Add-Py $pythonOverride '明确指定的解释器' '' $true
        if(!$cand.Count){Result 'FAIL' '指定的 Python' "不是可用的解释器文件，或路径指向商店别名。$pythonOverride" '请指定真实的 python.exe 路径。';return}
    }else{
        if($engineRoot){ Add-Py (Join-Path $engineRoot '.venv\Scripts\python.exe') 'Basalt 自动选择的引擎虚拟环境' '' $true }
        $hasEngineVenv=($cand.Count -gt 0)
        $pc=@(Get-Command python.exe -CommandType Application -All -ErrorAction SilentlyContinue)
        if($pc.Count -gt 0){
            if($pc[0].Path -notmatch '(?i)[\\/]Microsoft[\\/]WindowsApps[\\/]'){ Add-Py $pc[0].Path 'PATH 的首个 python.exe' '' (!$hasEngineVenv) }
            elseif(!$hasEngineVenv){Result 'WARN' 'PATH 中的 python' 'PATH 的 python 指向应用执行别名，未启动商店。' '若已安装解释器，请显式指定真实的 python.exe，或调整 PATH。'}
        }
        if($env:VIRTUAL_ENV){Add-Py (Join-Path $env:VIRTUAL_ENV 'Scripts\python.exe') 'VIRTUAL_ENV 指向的环境'}
        foreach($cmd in $pc){Add-Py $cmd.Path 'PATH 中的其他解释器'}
        # Read installed interpreters from the launcher without requesting automatic installation.
        foreach($py in @(Get-Command py.exe -CommandType Application -All -ErrorAction SilentlyContinue)){
            if($py.Path -match '(?i)[\\/]Microsoft[\\/]WindowsApps[\\/]'){continue}
            $ls=Run-CheckExe $py.Path '-0p' $work 7
            if($ls.Code -eq 0){
                foreach($ln in ($ls.Text -split '\r?\n')){
                    if($ln -match '(?i)([a-z]:\\.*?python(?:3(?:\.\d+)?)?\.exe)\s*$'){ Add-Py $Matches[1] 'Python Launcher 登记的解释器' }
                }
            }
        }
        foreach($h in @('HKCU:\SOFTWARE\Python','HKLM:\SOFTWARE\Python')){
            foreach($company in @(Get-ChildItem -LiteralPath $h -ErrorAction SilentlyContinue)){
                foreach($tag in @(Get-ChildItem -LiteralPath $company.PSPath -ErrorAction SilentlyContinue)){
                    $rk=Get-Item -LiteralPath (Join-Path $tag.PSPath 'InstallPath') -ErrorAction SilentlyContinue
                    if($null -eq $rk){continue}
                    Add-Py ($rk.GetValue('ExecutablePath')) '注册表登记的解释器'
                    $folder=$rk.GetValue('')
                    if($folder){Add-Py (Join-Path $folder 'python.exe') '注册表登记的解释器'}
                }
            }
        }
    }
    $chosen=$null;$info=$null;$obs=@();$primaryBad=$null
    foreach($item in $cand){
        $probe=Run-Py $item.File $item.Prefix $verProbe $work 12 '-I -B'
        $v=$null
        if($probe.Code -eq 0){try{$v=($probe.Text.Trim() -split '\r?\n' | Where-Object {$_ -match '^\{"version":'} | Select-Object -Last 1) | ConvertFrom-Json -ErrorAction Stop}catch{}}
        if($v -and $v.impl -eq 'cpython' -and $v.major -eq 3 -and $v.minor -ge 12 -and $v.bits -eq 64 -and $v.plat -eq 'win-amd64'){
            $chosen=$item;$info=$v;break
        }
        if($v){$reason="$($item.File) ($($v.impl) $($v.version) / $($v.plat))"}else{$reason="$($item.File)（无法运行或读取版本）"}
        if($item.Primary){$primaryBad=$reason}
        $obs+=$reason
    }
    if(!$chosen){
        $msg='没有检测到兼容的 CPython 3.12 或更高的 3.x x64。'
        if($obs.Count){$msg+=' 已探测到 '+($obs -join '，')}
        Result 'FAIL' 'Python 解释器' $msg '安装或启用 Windows x64 的 CPython 3.12+，也可显式指定实际 python.exe。'
        Result 'INFO' 'Python 已安装依赖' '缺少可用解释器，未执行依赖检查。' ''
        return
    }
    if($isBundle -and !$override){
        if(![string]::Equals([IO.Path]::GetFullPath([string]$info.base_prefix),[IO.Path]::GetDirectoryName($privateBase),[StringComparison]::OrdinalIgnoreCase) -or $info.version -ne '3.12.10'){
            Result 'FAIL' '包内 Python 环境' ('虚拟环境关联的基础 Python 为 '+$info.base_prefix+'，版本 '+$info.version+'。') '请重新运行 Scripts\离线安装环境.bat，修复当前目录的环境。'
            return
        }
    }
    $which=$info.path
    Result 'OK' 'Python 解释器' "$($chosen.Label) $which ($($info.version) / $($info.plat))" ''
    if ($primaryBad -and !$override){
        Result 'WARN' '默认 Python 与所检环境不同' "首选解释器不兼容或不可用：$primaryBad。后续检查使用 $which。" ('启动 Basalt 时使用 --python "'+$which+'"，或调整默认解释器。')
    }elseif(!$chosen.Primary -and !$override){
        Result 'WARN' 'Basalt 的 Python 选择' '找到可用 Python，但不能确认 Basalt 会自动选中它。' ('启动 Basalt 时使用 --python "'+$which+'"，或在相应虚拟环境中启动。')
    }
    $pip=Run-CheckExe $which '-B -P -m pip --disable-pip-version-check --version' $work 15
    $depsSrc=@"
import importlib, importlib.metadata as meta, json
pins = [("numpy","numpy","2.5.3"),("jinja2","jinja2","3.1.6"),("markupsafe","markupsafe","3.0.3"),("regex","regex","2026.9.10"),("pyyaml","yaml","6.0.3"),("tqdm","tqdm","4.70.1"),("pillow","PIL","12.3.0"),("pypdf","pypdf","7.0.1"),("psutil","psutil","7.2.2"),("colorama","colorama",None)]
ok,fail,warn=[],[],[]
for pkg,module,want in pins:
    try: got=meta.version(pkg)
    except meta.PackageNotFoundError:
        fail.append("MISSING " + pkg + (("=="+want) if want else ""))
        continue
    try: importlib.import_module(module)
    except (Exception,SystemExit) as exc:
        fail.append("IMPORT " + pkg + " (" + type(exc).__name__ + ": " + str(exc) + ")")
        continue
    if want and got != want: warn.append(pkg+"=="+got+" / "+want)
    else: ok.append(pkg+"=="+got)
print(json.dumps(dict(ok=ok,fail=fail,warn=warn),ensure_ascii=True))
"@
    $deps=Run-Py $which '' $depsSrc $work 40 '-B -P'
    $d=$null
    if($deps.Code -eq 0){try{$d=($deps.Text.Trim() -split '\r?\n' | Where-Object {$_ -match '^\{"ok":'} | Select-Object -Last 1) | ConvertFrom-Json -ErrorAction Stop}catch{}}
    if(!$d){Result 'FAIL' 'Python 已安装依赖' ('解释器未完成导入检查。'+$deps.Text.Trim()) '检查解释器是否可用，以及本机原生扩展是否可加载。'}
    else{
        if($d.fail.Count){$bad=(($d.fail | ForEach-Object {$_ -replace '^MISSING ','缺少 ' -replace '^IMPORT ','无法导入 '}) -join '；');Result 'FAIL' 'Python 已安装依赖' $bad ('在 "'+$which+'" 对应的环境内补装或修复所列包。')}
        if($d.warn.Count){Result 'WARN' '依赖版本与 Basalt v0.7.1 不同' ('下列包可导入，各项列出已装版本 / 发布版要求：'+($d.warn -join '，')) '若需要复现 v0.7.1 的环境，在该解释器中安装对应版本。'}
        if($d.ok.Count){Result 'OK' '已验证可导入的依赖' ($d.ok -join '，') ''}
    }
    if($pip.Code -eq 0){
        $pc=Run-CheckExe $which '-B -P -m pip --disable-pip-version-check check' $work 35
        if($pc.Code -eq 0){Result 'OK' 'pip check' '该解释器中未发现包元数据报告的缺失或冲突。' ''}
        else{Result 'WARN' 'pip check' $pc.Text.Trim() '请核对上方报告中的缺包、版本冲突或检查错误。'}
    } else {
        $pipReason=if($pip.Text -match '(?m)No module named pip\s*$') {'此 Python 环境未安装 pip。'} else {'此 Python 环境的 pip 未能运行。' + $pip.Text.Trim()}
        $uv=Get-Command uv.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if($uv){
            $uvArgs='--offline --no-config --no-python-downloads pip check --color never --python "'+$which+'"'
            $pc=Run-CheckExe $uv.Path $uvArgs $work 35
            if($pc.Code -eq 0){Result 'OK' 'Python 包依赖一致性' ($pipReason+'已用 uv pip check 检查同一环境，未发现依赖冲突。') ''}
            else{Result 'WARN' 'Python 包依赖一致性' ($pipReason+'uv pip check 返回：'+$pc.Text.Trim()) '请核对上方报告中的缺包、版本冲突或检查错误。'}
        } else {
            Result 'INFO' 'Python 包依赖一致性' ($pipReason+'也未找到 uv，已跳过包元数据一致性检查。上方逐包导入结果仍然有效。') ''
        }
    }
    if($engineRoot -and (Test-Path -LiteralPath (Join-Path $engineRoot 'serve\server.py') -PathType Leaf)){
        $src='import importlib,json,sys;from pathlib import Path;r=Path.cwd().resolve();sys.path.insert(0,str(r));m=importlib.import_module("serve.server");s=Path(m.__file__).resolve();assert s==(r/"serve"/"server.py").resolve(),s;print(json.dumps(str(s)))'
        $module=Run-Py $which '' $src $engineRoot 35 '-B -P'
        if($module.Code -eq 0){Result 'OK' 'Basalt 服务模块' '已从检测到的引擎目录导入 serve.server，未启动服务。' ''}
        else{Result 'FAIL' 'Basalt 服务模块' ('无法导入已检测引擎的 serve.server。'+$module.Text.Trim()) '核对该解释器的依赖，以及所选引擎是否完整。'}
    }elseif($engineRoot){Result 'WARN' 'Basalt 服务模块' '已发现引擎目录，但无法定位其中的 serve.server，未做服务模块导入测试。' '可指定完整的 Basalt 安装实例以复查。'}
    else{Result 'INFO' 'Basalt 服务模块' '未指定或识别引擎实例，已按独立 Python 环境检查。' ''}
}
Write-Host 'Basalt 本机运行依赖检测（Windows x64 / CUDA 13）' -ForegroundColor Cyan
if ($env:BASALT_CHECK_HINT -or $env:BASALT_CHECK_PY) { Write-Host '本次将优先检查命令行指定的运行环境。' }
$steps=[ordered]@{'已安装的 Basalt'='Find-BasaltEngine';'Windows、NVIDIA 与运行库'='Check-Native';'Python 与已安装的依赖'='Check-Python'}
$internalError=$false
foreach ($label in $steps.Keys) {
    Section $label
    try { & ($steps[$label]) }
    catch { $internalError=$true; Result 'WARN' '本组未能完成检测' $_.Exception.Message '本组结果不完整，请根据错误信息复核。' }
}
Write-Host ''
Write-Host '================ 检测结果 ================' -ForegroundColor Cyan
$bad=@($script:allResults | Where-Object Level -eq 'FAIL')
$warn=@($script:allResults | Where-Object Level -eq 'WARN')
$ok=@($script:allResults | Where-Object Level -eq 'OK')
Write-Host ('通过 {0} 项，缺失或异常 {1} 项，需确认 {2} 项。' -f $ok.Count,$bad.Count,$warn.Count)
if ($bad.Count -eq 0 -and $warn.Count -eq 0) {Write-Host '已执行的依赖检查均通过。' -ForegroundColor Green}
foreach ($r in @($bad)+@($warn)) {
    $prefix=if ($r.Level -eq 'FAIL') {'缺失或异常'} else {'需确认'}
    Write-Host ('- [{0}] {1}  {2}' -f $prefix,$r.Name,$r.Detail)
    if ($r.Fix) { Write-Host ('  建议：' + $r.Fix) }
}
Write-Host ''
Write-Host '检测结束，按任意键退出。'
if ($internalError){ exit 2 }
if ($bad.Count){ exit 1 }
if ($warn.Count){ exit 2 }
exit 0
