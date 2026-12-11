@echo off
setlocal EnableExtensions
title DSH model context align
set "ALIGN_SELF=%~f0"
set "ALIGN_MARK=#!PS-BEGIN"
set "ALIGN_CFGARG="
set "ALIGN_DRY=0"
set "ALIGN_DEFAULT=0"
set "ALIGN_COMPACT=1"

:args
if "%~1"=="" goto :run
if /i "%~1"=="-dry-run"    (set "ALIGN_DRY=1" & shift & goto :args)
if /i "%~1"=="-default"    (set "ALIGN_DEFAULT=1" & shift & goto :args)
if /i "%~1"=="-no-compact" (set "ALIGN_COMPACT=0" & shift & goto :args)
set "ALIGN_CFGARG=%~1"
shift
goto :args

:run
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s=[IO.File]::ReadAllText($env:ALIGN_SELF); $i=$s.LastIndexOf($env:ALIGN_MARK); if ($i -lt 0) { exit 9 }; Invoke-Expression $s.Substring($i + $env:ALIGN_MARK.Length)"
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
  echo.
  echo   Finished with errors ^(exit %RC%^). Closing in 30 seconds.
  ping -n 31 127.0.0.1 >nul 2>&1
  exit /b %RC%
)
rem keep the summary on screen for a moment, then close
ping -n 4 127.0.0.1 >nul 2>&1
exit /b 0

#!PS-BEGIN
$ErrorActionPreference = 'Stop'

$rSelf   = $env:ALIGN_SELF
$rDir    = Split-Path -Parent $rSelf
$rDry    = $env:ALIGN_DRY -eq '1'
$rDef    = $env:ALIGN_DEFAULT -eq '1'
$rCompact= $env:ALIGN_COMPACT -eq '1'
$rArg    = $env:ALIGN_CFGARG

function Info([string]$s) { Write-Host $s }
function Warn([string]$s) { Write-Host $s -ForegroundColor Yellow }
function Bad ([string]$s) { Write-Host $s -ForegroundColor Red }
function Die ([string]$s) { Bad ('  ' + $s); exit 1 }

function Read-Json([string]$path) {
  $raw = [System.IO.File]::ReadAllText($path)
  return ($raw | ConvertFrom-Json)
}

function Prop([object]$obj, [string]$name) {
  if ($null -eq $obj) { return $null }
  $p = $obj.PSObject.Properties[$name]
  if ($null -eq $p) { return $null }
  return $p.Value
}

# ---------------------------------------------------------------- 1. basalt root
$rRoots = New-Object System.Collections.Generic.List[object]
$rProbe = $rDir
for ($depth = 0; $depth -lt 4; $depth++) {
  foreach ($sub in @('', 'basalt')) {
    $cand = if ($sub -eq '') { $rProbe } else { Join-Path $rProbe $sub }
    $cfgDir = Join-Path $cand 'config'
    if (-not (Test-Path -LiteralPath $cfgDir)) { continue }
    $files = @(Get-ChildItem -LiteralPath $cfgDir -Filter '*_config*.json' -File -ErrorAction SilentlyContinue |
               Where-Object { $_.Name -notlike '*.totals.json' })
    if ($files.Count -gt 0 -and -not $rRoots.Contains($cand)) { $rRoots.Add($cand) }
  }
  $rProbe = Split-Path -Parent $rProbe
  if ([string]::IsNullOrEmpty($rProbe)) { break }
}
if ($rRoots.Count -eq 0) {
  Die 'No basalt config folder found. Put this file next to basalt\, or drop the *_config.json on it.'
}
$rBasalt = $rRoots[0]
$rCfgDir = Join-Path $rBasalt 'config'
$rAllJson = @(Get-ChildItem -LiteralPath $rCfgDir -Filter '*_config*.json' -File |
              Where-Object { $_.Name -notlike '*.totals.json' } | Sort-Object Name)

# ------------------------------------------------------- 2. which config is live
$rChosen = @()
if ($rArg -and $rArg -match '\.json$') {
  $p = if ([System.IO.Path]::IsPathRooted($rArg)) { $rArg } else { Join-Path $rDir $rArg }
  if (-not (Test-Path -LiteralPath $p)) { Die ("Config not found: " + $p) }
  $rChosen = @(Get-Item -LiteralPath $p)
} else {
  $rLaunchers = @(Get-ChildItem -LiteralPath $rBasalt -Filter '*.bat' -File -ErrorAction SilentlyContinue)
  $rCliCtx = $null
  $rCliCfg = $null
  foreach ($b in $rLaunchers) {
    $t = ''
    try { $t = [System.IO.File]::ReadAllText($b.FullName) } catch { continue }
    if ($t -notmatch 'basalt\.exe') { continue }
    $mc = [regex]::Match($t, '--max-context\s+([0-9]+)')
    if ($mc.Success) { $rCliCtx = [int]$mc.Groups[1].Value }
    $m1 = [regex]::Match($t, '--config\s+"([^"]+)"')
    if ($m1.Success) { $rCliCfg = $m1.Groups[1].Value }
    else {
      $m2 = [regex]::Match($t, '--config\s+([^\s"]+)')
      if ($m2.Success) { $rCliCfg = $m2.Groups[1].Value }
    }
    if ($rCliCfg) {
      $abs = if ([System.IO.Path]::IsPathRooted($rCliCfg)) { $rCliCfg } else { Join-Path $b.DirectoryName $rCliCfg }
      if (Test-Path -LiteralPath $abs) { $rChosen = @(Get-Item -LiteralPath $abs); break }
      $rCliCfg = $null
    }
  }
  if ($rChosen.Count -eq 0) {
    if ($rAllJson.Count -eq 1) {
      $rChosen = @($rAllJson[0])
    } else {
      $rChosen = @($rAllJson | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
      Warn ('  multiple config files; using the newest: ' + $rChosen[0].Name)
    }
  }
}

# ------------------------------------------------------------ 3. read parameters
$rModels = New-Object System.Collections.Generic.List[object]
$rPort   = $null
$rSource = 'json'

foreach ($f in $rChosen) {
  $cfg = Read-Json $f.FullName
  $sp = Prop $cfg 'server'
  if ($null -ne $sp) {
    $pv = Prop $sp 'port'
    if ($null -ne $pv) { $rPort = [int]$pv }
  }
  $engCtx = $null
  $ep = Prop $cfg 'engine'
  if ($null -ne $ep) {
    $ev = Prop $ep 'max-context'
    if ($null -ne $ev) { $engCtx = [int]$ev }
  }
  foreach ($m in @(Prop $cfg 'models')) {
    $alias = [string](Prop $m 'alias')
    if ([string]::IsNullOrWhiteSpace($alias)) {
      $mf = [string](Prop $m 'model')
      $alias = [System.IO.Path]::GetFileNameWithoutExtension($mf)
    }
    $ctx = $rCliCtx
    if ($null -eq $ctx) { $ctx = Prop $m 'max-context' }
    if ($null -eq $ctx) { $ctx = $engCtx }
    if ($null -eq $ctx -or [int]$ctx -le 0) {
      Die ('No max-context for model "' + $alias + '" in ' + $f.Name)
    }
    $rModels.Add([pscustomobject]@{ id = $alias; ctx = [int]$ctx; from = $f.Name })
  }
}
if ($rModels.Count -eq 0) { Die 'No models found in the selected config.' }
if ($null -ne $rCliCtx) { $rSource = 'launcher --max-context' }
if ($null -eq $rPort -or $rPort -le 0) { $rPort = 8080 }

# --------------------------------------------------- 4. live service (optional)
$rLive = $null
try {
  $h = Invoke-RestMethod -Uri ('http://127.0.0.1:' + $rPort + '/health') -TimeoutSec 2 -ErrorAction Stop
  if ($h.status -eq 'ok' -and $null -ne $h.max_context -and [int]$h.max_context -gt 0) {
    $rLive = $h
    $rSource = 'live /health'
    foreach ($mm in $rModels) {
      if ($mm.id -eq [string]$h.model) { $mm.ctx = [int]$h.max_context }
    }
  }
} catch { }

# ------------------------------------------------------------------ 5. dedupe
$rFinal = New-Object System.Collections.Generic.List[object]
foreach ($mm in $rModels) {
  $hit = $false
  foreach ($x in $rFinal) { if ($x.id -eq $mm.id) { $hit = $true; if ($mm.ctx -gt $x.ctx) { $x.ctx = $mm.ctx } } }
  if (-not $hit) { $rFinal.Add($mm) }
}

# ------------------------------------------------------------- 6. dsh location
$rHome = $env:DSH_HOME
if ([string]::IsNullOrWhiteSpace($rHome)) { $rHome = Join-Path $env:USERPROFILE '.dsh' }
$rProfile = Join-Path $rHome 'profiles\desktop'
$rPatch = Join-Path $rProfile 'cordis.patch.yml'

# --------------------------------------------------------------- 7. build block
function Read-Lines([string]$path) {
  $arr = @()
  if (Test-Path -LiteralPath $path) { $arr = [System.IO.File]::ReadAllLines($path) }
  return ,$arr
}

function Find-Entry([object]$src, [string]$id) {
  for ($i = 0; $i -lt $src.Count; $i++) {
    if ($src[$i] -match ('^-\s+id:\s*"?' + [regex]::Escape($id) + '"?\s*$')) { return $i }
  }
  return -1
}

function Splice([object]$src, [object]$add, [string]$id) {
  $start = Find-Entry $src $id
  $out = New-Object System.Collections.Generic.List[string]
  if ($start -ge 0) {
    $end = $src.Count - 1
    for ($j = $start + 1; $j -lt $src.Count; $j++) {
      if ($src[$j] -match '^-\s+id:') { $end = $j - 1; break }
    }
    while ($end -gt $start -and $src[$end].Trim() -eq '') { $end -= 1 }
    for ($k = 0; $k -lt $start; $k++) { $out.Add($src[$k]) }
    foreach ($b in $add) { $out.Add($b) }
    $next = $end + 1
    while ($next -lt $src.Count -and $src[$next].Trim() -eq '') { $next += 1 }
    if ($next -lt $src.Count) { $out.Add('') }
    for ($k = $next; $k -lt $src.Count; $k++) { $out.Add($src[$k]) }
  } elseif ($src.Count -eq 1 -and $src[0].Trim() -eq '[]') {
    foreach ($b in $add) { $out.Add($b) }
  } elseif ($src.Count -eq 0) {
    foreach ($b in $add) { $out.Add($b) }
  } else {
    for ($k = 0; $k -lt $src.Count; $k++) { $out.Add($src[$k]) }
    if ($src[$src.Count - 1].Trim() -ne '') { $out.Add('') }
    foreach ($b in $add) { $out.Add($b) }
  }
  return $out
}

function Save-Lines([string]$path, [object]$result) {
  $nl  = [Environment]::NewLine
  $new = ($result -join $nl) + $nl
  $old = $null
  if (Test-Path -LiteralPath $path) { $old = [System.IO.File]::ReadAllText($path) }
  if ($old -eq $new) { return 'same' }
  if ($old -ne $null) {
    $stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    Copy-Item -LiteralPath $path -Destination ($path + '.bak-' + $stamp) -Force
  }
  $d = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($path, $new, $utf8)
  return 'written'
}

$rModelBlock = New-Object System.Collections.Generic.List[string]
$rModelBlock.Add('- id: llm-pi-ai')
$rModelBlock.Add('  name: "@deepseek-ai/dsh-llm-pi-ai"')
$rModelBlock.Add('  config:')
$rModelBlock.Add('    providers:')
$rModelBlock.Add('      qwen4:')
$rModelBlock.Add('        displayName: qwen4')
$rModelBlock.Add('        apiKeyEnv: QWEN4_API_KEY')
$rModelBlock.Add('        api: openai-completions')
$rModelBlock.Add('        baseURL: http://127.0.0.1:' + $rPort + '/v1')
$rModelBlock.Add('        models:')
foreach ($mm in $rFinal) {
  $rModelBlock.Add('          - id: ' + $mm.id)
  $rModelBlock.Add('            name: ' + $mm.id)
  $rModelBlock.Add('            contextWindow: ' + $mm.ctx)
}

Info ''
Info ('  config   : ' + ($rChosen | ForEach-Object { $_.FullName }) )
Info ('  source   : ' + $rSource)
Info ('  port     : ' + $rPort)
foreach ($mm in $rFinal) { Info ('  model    : ' + $mm.id + '  contextWindow=' + $mm.ctx) }
Info ('  dsh patch: ' + $rPatch)
Info ''

if ($rDry) {
  Info '  [dry-run] nothing written.'
  exit 0
}

$rResult = Splice (Read-Lines $rPatch) $rModelBlock 'llm-pi-ai'

if ($rCompact) {
  $minCtx = ($rFinal | Measure-Object -Property ctx -Minimum).Minimum
  $head = [Math]::Min(24576, [Math]::Max(1024, [int]($minCtx / 4)))
  $rCompactBlock = @(
    '- id: compaction-basic'
    '  name: "@deepseek-ai/dsh-compaction-basic"'
    '  config:'
    ('    headroomTokens: {0}' -f $head)
    '    thresholdRatio: 0.75'
    '    retainRatio: 0.12'
  )
  $rResult = Splice $rResult $rCompactBlock 'compaction-basic'
}

if ($rDef) {
  $first = $rFinal[0]
  $rDefaultBlock = @(
    '- id: agent-default-model'
    '  name: "@deepseek-ai/dsh-agent-default-model"'
    '  config:'
    '    provider: qwen4'
    ('    model: {0}' -f $first.id)
  )
  $rResult = Splice $rResult $rDefaultBlock 'agent-default-model'
}

$rState = Save-Lines $rPatch $rResult
if ($rState -eq 'same') {
  Info '  [--] patch already aligned.'
} else {
  $check = [System.IO.File]::ReadAllText($rPatch)
  foreach ($mm in $rFinal) {
    $pat = '(?s)-\s+id:\s*' + [regex]::Escape($mm.id) + '\s+name:.*?contextWindow:\s*' + $mm.ctx + '\b'
    if ($check -notmatch $pat) { Bad ('  [!!] verification failed for ' + $mm.id); exit 1 }
  }
  Info '  [ok] patch written and verified.'
}

# ----------------------------------------------------------- 8. credentials ref
$rCred = Join-Path $rHome '.credentials.yaml'
$rCredLines = Read-Lines $rCred
$rHasKey = $false
foreach ($l in $rCredLines) { if ($l -match '^\s*QWEN4_API_KEY\s*:') { $rHasKey = $true; break } }
if ($rHasKey) {
  Info '  [--] QWEN4_API_KEY already present.'
} elseif ($rCredLines.Count -eq 0) {
  $rCredNew = @('version: 1', 'refs:', '  QWEN4_API_KEY: basalt-local')
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($rCred, (($rCredNew -join [Environment]::NewLine) + [Environment]::NewLine), $utf8)
  Info '  [ok] .credentials.yaml created.'
} else {
  Warn '  [!!] .credentials.yaml exists without QWEN4_API_KEY; add it under refs: yourself.'
}

$minAll = ($rFinal | Measure-Object -Property ctx -Minimum).Minimum
if ($rCompact) {
  $head2 = [Math]::Min(24576, [Math]::Max(1024, [int]($minAll / 4)))
  $thr = [int][Math]::Min([Math]::Floor($minAll * 0.75), $minAll - $head2)
  Info ('  compaction will trigger at ~' + $thr + ' tokens')
}
Info ''
Info '  Done. Restart DeepSeek Harness to apply.'
exit 0
