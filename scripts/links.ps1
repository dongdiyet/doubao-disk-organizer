<#
.SYNOPSIS
    扫描快捷方式，找出目标已不存在的死链，并按规则修复或集中到待删除区。

.DESCRIPTION
    只读预检 → 分类 → 可选落地。判定链：
      1. 解析 .lnk / .url 的目标路径（.lnk 用 WScript.Shell，.url 读 [InternetShortcut] URL）
      2. 目标存在 → 正常
      3. 目标不存在但文件名能在候选根目录里找到同名可执行文件 → REPAIR（自动改指）
      4. 目标不存在且找不到 → DEAD（挪进待删除区）
      5. 指向卸载程序的（Uninstall / unins000 / uninst）→ UNINSTALLER，单独列，不动

.PARAMETER Roots
    要扫的快捷方式目录，默认桌面 + 公共桌面 + 开始菜单（用户与全局）。

.PARAMETER SearchRoot
    修复时去哪些根目录找同名可执行文件，默认 D:\ 与 C:\。

.PARAMETER PassThru
    把每个快捷方式的明细（Path/State/Target/NewTarget）作为对象输出。不加时只打印汇总，便于直接在控制台看。

.PARAMETER Fix
    真正落地：DEAD 的挪进 -Quarantine，REPAIR 的改指。不给就只出清单。

.PARAMETER Quarantine
    DEAD 快捷方式的去向，默认 16_待删除\失效快捷方式。

.EXAMPLE
    .\links.ps1
    .\links.ps1 -Fix -Quarantine 'D:\16_待删除\失效快捷方式'
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string[]]$Roots,
    [string[]]$SearchRoot = @('D:\', 'C:\'),
    [switch]$Fix,
    [switch]$PassThru,
    [string]$Quarantine = 'D:\16_待删除\失效快捷方式'
)

$ErrorActionPreference = 'Continue'

if (-not $Roots) {
    $Roots = @(
        "$env:USERPROFILE\Desktop",
        "$env:PUBLIC\Desktop",
        "$env:APPDATA\Microsoft\Windows\Start Menu",
        "$env:ProgramData\Microsoft\Windows\Start Menu"
    )
}

$shell = New-Object -ComObject WScript.Shell
$exeCache = @{}

function Find-Target {
    param([string]$Leaf, [string]$Parent)
    # 不做全盘枚举：全盘找同名文件会跑几十分钟。
    # 只在候选根目录下、按"同名父目录 + 同名文件"一层层试探，成本与目录数成正比而不是与文件数成正比。
    foreach ($root in $SearchRoot) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        # 1) 候选根目录下直接有同名文件
        $direct = Join-Path $root $Leaf
        if (Test-Path -LiteralPath $direct -PathType Leaf) { return $direct }
        # 2) 候选根目录\同名父目录\同名文件
        if ($Parent) {
            $p1 = Join-Path (Join-Path $root $Parent) $Leaf
            if (Test-Path -LiteralPath $p1 -PathType Leaf) { return $p1 }
        }
        # 3) 候选根目录的子目录里找同名父目录，再拼同名文件（只下探一层）
        foreach ($sub in Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue) {
            if ($Parent -and $sub.Name -eq $Parent) {
                $p2 = Join-Path $sub.FullName $Leaf
                if (Test-Path -LiteralPath $p2 -PathType Leaf) { return $p2 }
            }
            if ($Parent) {
                $p3 = Join-Path (Join-Path $sub.FullName $Parent) $Leaf
                if (Test-Path -LiteralPath $p3 -PathType Leaf) { return $p3 }
            }
        }
    }
    return $null
}

$rows = [System.Collections.Generic.List[object]]::new()

foreach ($root in $Roots) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue -Include *.lnk, *.url) {
        $target = ''
        if ($f.Extension -eq '.lnk') {
            try {
                $sc = $shell.CreateShortcut($f.FullName)
                $target = $sc.TargetPath
            } catch { $target = '' }
        }
        else {
            $u = Get-Content -LiteralPath $f.FullName -ErrorAction SilentlyContinue | Where-Object { $_ -like 'URL=*' } | Select-Object -First 1
            if ($u) { $target = $u.Substring(4).Trim() }
        }

        $state = 'OK'
        $note = ''
        $newTarget = ''

        if ([string]::IsNullOrWhiteSpace($target)) {
            $state = 'NO_TARGET'
        }
        elseif ($target -match '^(https?|mailto|ms-|steam|file):') {
            $state = 'URL'
        }
        elseif (-not (Test-Path -LiteralPath $target)) {
            $leaf = Split-Path -Leaf $target
            if ($leaf -match '(?i)^(unins|uninst|uninstall)') { $state = 'UNINSTALLER'; $note = '指向卸载程序且已不存在' }
            else {
                $parent = Split-Path -Leaf (Split-Path -Parent $target)
                $found = Find-Target -Leaf $leaf -Parent $parent
                if ($found) { $state = 'REPAIR'; $newTarget = $found; $note = "目标已不在，发现同名文件：$found" }
                else { $state = 'DEAD'; $note = "目标不存在：$target" }
            }
        }

        $rows.Add([pscustomobject]@{
                Shortcut = $f.FullName
                Target   = $target
                State    = $state
                Note     = $note
                NewTarget = $newTarget
            })
    }
}

Write-Host ''
Write-Host '=== 汇总 ===' -ForegroundColor Cyan
foreach ($k in 'OK', 'URL', 'REPAIR', 'DEAD', 'UNINSTALLER', 'NO_TARGET') {
    $n = @($rows | Where-Object { $_.State -eq $k }).Count
    if ($n -gt 0) { Write-Host ("{0,-12} {1}" -f $k, $n) }
}

$bad = $rows | Where-Object { $_.State -in 'DEAD', 'REPAIR' }
if ($bad) {
    Write-Host ''
    Write-Host '=== 需要处理 ===' -ForegroundColor Yellow
    foreach ($r in $bad) {
        Write-Host ("[{0}] {1}" -f $r.State, $r.Shortcut)
        Write-Host ("        {0}" -f $r.Note) -ForegroundColor DarkGray
    }
}

if (-not $Fix) {
    Write-Host ''
    Write-Host '只出清单，未改动。加 -Fix 落地。' -ForegroundColor Cyan
    if ($PassThru) { $rows }
    return
}

foreach ($r in $bad) {
    if ($r.State -eq 'REPAIR' -and $r.NewTarget) {
        $sc = $shell.CreateShortcut($r.Shortcut)
        $sc.TargetPath = $r.NewTarget
        $sc.WorkingDirectory = Split-Path -Parent $r.NewTarget
        $sc.Save()
        Write-Host "  已改指  $($r.Shortcut) -> $($r.NewTarget)" -ForegroundColor Green
    }
    elseif ($r.State -eq 'DEAD') {
        if (-not (Test-Path -LiteralPath $Quarantine)) {
            New-Item -ItemType Directory -Path $Quarantine -Force | Out-Null
        }
        $dest = Join-Path $Quarantine (Split-Path -Leaf $r.Shortcut)
        if (Test-Path -LiteralPath $dest) {
            $dest = Join-Path $Quarantine ("{0} ({1}){2}" -f [System.IO.Path]::GetFileNameWithoutExtension($dest), (Get-Random -Maximum 9999), [System.IO.Path]::GetExtension($dest))
        }
        Move-Item -LiteralPath $r.Shortcut -Destination $dest
        Write-Host "  已隔离  $($r.Shortcut) -> $dest" -ForegroundColor Yellow
    }
}

if ($PassThru) { $rows }
