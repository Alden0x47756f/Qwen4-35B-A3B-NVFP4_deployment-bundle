@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul
set "BASALT_LAUNCH_CONFIG=config\qwen4-35b-a3b_config.json"
set "BASALT_RUN_SELF=%~f0"
set "BASALT_RUN_ROOT=%~dp0."
set "BASALT_RUN_PY="
set "BASALT_RUN_PREF="
set "BASALT_RUN_NOTRIM="
set "BASALT_RUN_PLAN="
set "BASALT_RUN_PAUSE="
if "%~1"=="" set "BASALT_RUN_PAUSE=1"
:args
if "%~1"=="" goto run
if /i "%~1"=="-NoTrim" goto no_trim
if /i "%~1"=="-PlanOnly" goto plan
if /i "%~1"=="-Preferred" goto preferred
if /i "%~1"=="-Python" goto python
if /i "%~1"=="-BasaltRoot" goto root
if /i "%~1"=="-Help" goto help
if /i "%~1"=="--help" goto help
if "%~1"=="/?" goto help
goto bad_args
:no_trim
set "BASALT_RUN_NOTRIM=1"
goto next
:plan
set "BASALT_RUN_PLAN=1"
goto next
:preferred
if "%~2"=="" goto bad_args
set "BASALT_RUN_PREF=%~2"
shift
goto next
:python
if "%~2"=="" goto bad_args
set "BASALT_RUN_PY=%~f2"
shift
goto next
:root
if "%~2"=="" goto bad_args
set "BASALT_RUN_ROOT=%~f2"
shift
:next
shift
goto args
:bad_args
echo 参数有误。用 -Help 查看用法。
exit /b 2
:help
echo 用法：双击启动，或在 CMD 中运行 "%~nx0" [-PlanOnly] [-NoTrim] [-Preferred GiB]
echo   -PlanOnly   只显示内存与清理计划。
echo   -NoTrim     跳过清理，以当前用户身份启动模型。
echo   -Preferred  为本次运行指定常驻专家预算，单位 GiB。默认读取模型配置。
echo   -BasaltRoot 和 -Python 可覆盖引擎目录和解释器路径。
exit /b 0
:run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "$ErrorActionPreference='Stop'; $s=[IO.File]::ReadAllText($env:BASALT_RUN_SELF); $m=([string][char]10)+'# --- BASALT POWERSHELL ---'; $i=$s.IndexOf($m,[StringComparison]::Ordinal); if($i -lt 0){throw 'Missing launcher payload'}; $p=@{BasaltRoot=$env:BASALT_RUN_ROOT; NoTrim=[bool]$env:BASALT_RUN_NOTRIM; PlanOnly=[bool]$env:BASALT_RUN_PLAN}; if($env:BASALT_RUN_PY){$p.Python=$env:BASALT_RUN_PY}; if($env:BASALT_RUN_PREF){$p.Preferred=$env:BASALT_RUN_PREF}; & ([ScriptBlock]::Create($s.Substring($i+$m.Length))) @p; exit $LASTEXITCODE"
set "rc=%errorlevel%"
if not "%rc%"=="0" if defined BASALT_RUN_PAUSE (
  echo 启动已退出，退出码 %rc%。请查看上方信息，按任意键关闭。
  pause >nul
)
exit /b %rc%

# --- BASALT POWERSHELL ---
[CmdletBinding()]
param(
    [string]$BasaltRoot = '',
    [ValidateRange(0, 1048576)][double]$Preferred = 0,
    [switch]$NoTrim,
    [switch]$PlanOnly,
    [string]$Python = ''
)
$ErrorActionPreference = 'Stop'
$BasaltRoot = [IO.Path]::GetFullPath($BasaltRoot)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

function Get-Snapshot {
    try {
        $m = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory -OperationTimeoutSec 5
        $names = @('AvailableBytes','FreeAndZeroPageListBytes','StandbyCacheReserveBytes','StandbyCacheNormalPriorityBytes','StandbyCacheCoreBytes','CommitLimit','CommittedBytes')
        foreach ($n in $names) { if ($null -eq $m.$n) { throw "缺少计数器 $n" } }
        [pscustomobject]@{
            Available = [double]$m.AvailableBytes / 1GB
            Free = [double]$m.FreeAndZeroPageListBytes / 1GB
            Standby = ([double]$m.StandbyCacheReserveBytes + $m.StandbyCacheNormalPriorityBytes + $m.StandbyCacheCoreBytes) / 1GB
            CommitFree = ([double]$m.CommitLimit - $m.CommittedBytes) / 1GB
        }
    } catch { Write-Host "读取内存计数器失败，跳过清理：$_" }
}
function Show-Snapshot($tag, $m) {
    if ($null -ne $m) {
        Write-Host ('[{0}，GiB] 可用 {1:N2}，空闲及零页 {2:N2}，全部待机缓存 {3:N2}，剩余提交额度 {4:N2}' -f $tag,$m.Available,$m.Free,$m.Standby,$m.CommitFree)
    }
}
function Test-PurgeNeeded($m, [double]$target) {
    # Free + standby already counts as available. This is a trigger, not a RAM estimator.
    return ($null -ne $m -and $target -gt 0 -and $m.Free -lt $target -and $m.Standby -gt 0)
}
function Invoke-LowStandbyPurge {
    # Fixed payload. The elevated child only requests class 80, command 5.
    # Do not add model arguments, paths, or user-supplied code to it.
    $cs = @'
using System;
using System.Runtime.InteropServices;
public static class LowStandby {
    [StructLayout(LayoutKind.Sequential)] struct Luid { public uint Low; public int High; }
    [StructLayout(LayoutKind.Sequential)] struct TokenPrivilege { public uint Count; public Luid Id; public uint Attributes; }
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out Luid id);
    [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disable, ref TokenPrivilege state, uint len, IntPtr previous, IntPtr returned);
    [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int infoClass, ref int command, uint length);
    public static int Run() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return Marshal.GetLastWin32Error();
        try {
            var tp = new TokenPrivilege { Count=1, Attributes=2 };
            if (!LookupPrivilegeValue(null, "SeProfileSingleProcessPrivilege", out tp.Id)) return Marshal.GetLastWin32Error();
            bool ok = AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
            int error = Marshal.GetLastWin32Error();
            if (!ok || error!=0) return error!=0 ? error : 1;
            int cmd=5; // MemoryPurgeLowPriorityStandbyList
            return NtSetSystemInformation(80, ref cmd, sizeof(int));
        } finally { CloseHandle(token); }
    }
}
'@
    $code = "try { Add-Type -ErrorAction Stop -TypeDefinition @'`n" + $cs + "`n'@`nexit ([LowStandby]::Run()) } catch { exit 1 }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
    $systemDir = [Environment]::SystemDirectory
    $tool = Join-Path $systemDir 'WindowsPowerShell\v1.0\powershell.exe'
    try {
        $child = Start-Process -FilePath $tool -ArgumentList @('-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',$encoded) -WorkingDirectory $systemDir -Verb RunAs -WindowStyle Hidden -Wait -PassThru
        if ($child.ExitCode -ne 0) { Write-Host ('系统未完成低优先级待机页清理，返回码 0x{0:X8}，继续启动。' -f $child.ExitCode); return $false }
        return $true
    } catch { Write-Host "未获得清理权限或无法执行，继续启动。$($_.Exception.Message)"; return $false }
}

function Invoke-Serve([double]$budget, [string]$logFile) {
    $argv = @('serve','--config',$cfgPath,'--python',$Python)
    if ($budget -gt 0) { $argv += @('--resident-budget-gib', $budget.ToString([Globalization.CultureInfo]::InvariantCulture)) }
    # Windows PowerShell 5.1 represents native stderr as ErrorRecord under redirection.
    $ErrorActionPreference = 'Continue'
    Push-Location -LiteralPath $BasaltRoot
    try {
        & $exe @argv 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath $logFile | Out-Host
        return $LASTEXITCODE
    } finally { Pop-Location }
}

try {
    $exe = Join-Path $BasaltRoot 'bin\basalt.exe'
    $cfgPath = Join-Path $BasaltRoot $env:BASALT_LAUNCH_CONFIG
    if (-not $Python) { $Python = Join-Path $BasaltRoot '..\Env\.venv\Scripts\python.exe' }
    foreach ($p in @($exe,$cfgPath,$Python)) { if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "文件不存在：$p" } }
    $cfg = [IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
    if (@($cfg.models).Count -ne 1) { throw '本启动器对应单模型配置，请检查 models。' }
    $target = $Preferred
    if ($target -eq 0) {
        $b = $cfg.models[0].'resident-budget-gib'
        if ($null -eq $b) { $b = $cfg.engine.'resident-budget-gib' }
        if ($null -ne $b) { $target = [double]$b }
    }
    $port = if ($cfg.server.port) { [int]$cfg.server.port } else { 8080 }
    if ($target -gt 0) { Write-Host "配置/指定的常驻专家预算：$target GiB。" }
    else { Write-Host '未指定正数预算，继续沿用 Basalt 配置。' }
    $before = Get-Snapshot
    Show-Snapshot '启动前' $before
    $doPurge = -not $NoTrim -and (Test-PurgeNeeded $before $target)
    if ($doPurge) { Write-Host '空闲及零页少于预算且有待机缓存，将请求清理优先级 0 的待机页。' }
    else { Write-Host '跳过待机页清理。' }
    if ($PlanOnly) { Write-Host '[预览结束] 。'; exit 0 }
    $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    if ($listeners | Where-Object { $_.Port -eq $port }) { throw "端口 $port 已在监听。" }
    if ($doPurge -and (Invoke-LowStandbyPurge)) {
        Start-Sleep -Seconds 1
        $after = Get-Snapshot
        Show-Snapshot '清理后' $after
        if ($null -ne $after) {
            Write-Host ('同一时段差值（GiB）：全部待机缓存减少 {0:N2}，可用内存增加 {1:N2}。' -f ($before.Standby-$after.Standby),($after.Available-$before.Available))
        }
    }
    $log = Join-Path ([IO.Path]::GetTempPath()) ('basalt-start-{0}-{1}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'),$PID)
    Write-Host "启动日志：$log"
    Write-Host '请保留本窗口，按 Ctrl+C 停止服务。'
    $exitCode = Invoke-Serve $Preferred $log
    if ($exitCode -ne 0 -and $target -gt 0 -and (Test-Path -LiteralPath $log)) {
        $tail = (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine
        $m = [regex]::Match($tail,'(?im)^(?!.*\b(?:done|request)\b).*?--resident-budget-gib\s+([0-9]+(?:\.[0-9]+)?)\s+too high\b[^\r\n]*?\bmax(?:imum)?[\s:=]+([0-9]+(?:\.[0-9]+)?)')
        if ($m.Success) {
            $max = [double]::Parse($m.Groups[2].Value,[Globalization.CultureInfo]::InvariantCulture)
            $lower = [Math]::Floor(([decimal]$max - 0.2d) * 10) / 10
            if ($lower -gt 0 -and $lower -lt $target) {
                Write-Host "引擎报告预算过高，上限 $max GiB，本次以 $lower GiB 重试一次。重试日志：$log.retry"
                $exitCode = Invoke-Serve $lower "$log.retry"
            }
        }
    }
    exit $exitCode
} catch { Write-Host "启动失败：$($_.Exception.Message)" -ForegroundColor Red; exit 1 }
