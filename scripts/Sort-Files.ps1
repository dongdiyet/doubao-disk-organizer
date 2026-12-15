<#
.SYNOPSIS
    按计划文件批量移动文件/目录，全程记日志，可无损撤销。

.DESCRIPTION
    计划文件为 UTF-8 TSV，每行三列、无表头：
        Tag <TAB> From <TAB> To
    To 指向已存在的目录时，用源文件名落到该目录下；
    To 指向不存在的路径时，视为完整目标路径（可借此改名）。

    执行顺序：保护检查 → 全量预检 → 汇总 → 逐条落地。
    预检只读，先告诉你这一批有几条能成、几条路径写错，再决定要不要真动。

    每条移动都写进日志 TSV（Tag/From/To/Result），From 是移动前的真实路径，
    To 是移动后的真实路径（含自动加的 " (2)" 后缀）。
    New-UndoScript.ps1 读这份日志即可生成还原脚本。

    结果码：
        OK         已移动
        SAME       源父目录 == 目标目录且同名，原地不动
        MISSING    源不存在
        NO_DESTDIR 目标父目录不存在（不自动创建，防止路径写错时到处建空壳）
        PROTECTED  命中保护清单，拒绝移动
        OVERRIDDEN 命中保护清单但被 -Allow 显式放行，已移动
        INTO_SELF  目标在源目录内部，会造成自我嵌套
        BADPLAN    To 只有根路径，无法解析出目标名

.PARAMETER Protected
    额外的保护清单文件，一行一个路径前缀，`#` 开头为注释。
    绝对路径（含盘符）按该路径及其子路径拦截；相对名按"任何盘根下的这一项"拦截。
    内置清单始终生效：Windows / Program Files / Users / $RECYCLE.BIN / System Volume Information / Config.Msi 等。

.PARAMETER Strict
    预检发现问题（缺源、缺目标目录、目标在源内部、目标无法解析）就中止，不执行任何移动。

.EXAMPLE
    .\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Protected protected.txt -WhatIf
    .\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Protected protected.txt -Strict
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)][string]$Plan,
    [Parameter(Mandatory)][string]$Log,
    [string]$Protected,
    [switch]$Strict,
    [string[]]$Allow
)
# -WhatIf 由 CmdletBinding(SupportsShouldProcess) 自动提供，不要再手动声明同名参数

$ErrorActionPreference = 'Stop'

# ---------- 保护清单 ----------
$script:ProtectedPatterns = [System.Collections.Generic.List[string]]::new()

foreach ($n in @(
        'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users', 'Programs',
        '$RECYCLE.BIN', 'System Volume Information', 'Config.Msi', 'Recovery', 'MSOCache',
        'pagefile.sys', 'hiberfil.sys', 'swapfile.sys', 'bootmgr', 'BOOTNXT',
        'DumpStack.log', 'DumpStack.log.tmp'
    )) {
    $script:ProtectedPatterns.Add('^[A-Za-z]:\\' + [regex]::Escape($n) + '(\\|$)')
}

function Add-ProtectedFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "保护清单不存在：$Path" }
    $count = 0
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding utf8)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        if ($t -match '^[A-Za-z]:') {
            $full = [System.IO.Path]::GetFullPath($t).TrimEnd('\')
            $script:ProtectedPatterns.Add('^' + [regex]::Escape($full) + '(\\|$)')
        }
        else {
            $script:ProtectedPatterns.Add('^[A-Za-z]:\\' + [regex]::Escape($t.TrimEnd('\')) + '(\\|$)')
        }
        $count++
    }
    Write-Host "保护清单 $Path（$count 条）" -ForegroundColor DarkCyan
}

function Test-Protected {
    param([string]$Path)
    foreach ($p in $script:ProtectedPatterns) { if ($Path -match $p) { return $true } }
    return $false
}

# ---------- 显式放行 ----------
# 保护清单按目录名硬拦，但真实盘里会有"绿色软件被误放在 Programs 下"这种情况。
# -Allow 只接受精确路径（或该路径之下的子路径），不做通配，避免一条参数把整个目录放开。
$script:AllowPatterns = [System.Collections.Generic.List[string]]::new()
foreach ($a in @($Allow)) {
    if ([string]::IsNullOrWhiteSpace($a)) { continue }
    if ($a -notmatch '^[A-Za-z]:\\') { throw "-Allow 必须是绝对路径：$a" }
    $full = [System.IO.Path]::GetFullPath($a).TrimEnd('\')
    $script:AllowPatterns.Add('^' + [regex]::Escape($full) + '(\\|$)')
    Write-Host "显式放行：$full" -ForegroundColor Yellow
}

function Test-Allowed {
    param([string]$Path)
    foreach ($p in $script:AllowPatterns) { if ($Path -match $p) { return $true } }
    return $false
}

# ---------- 重名候选 ----------
# Reserved 让试算和落地算出同样的目标名：不动文件时靠它占位，避免两条计划都拿到同一个名字
$script:Reserved = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Get-UniquePath {
    param([string]$Dir, [string]$Name, [switch]$IsContainer)

    $candidate = Join-Path $Dir $Name
    if (-not (Test-Path -LiteralPath $candidate) -and -not $script:Reserved.Contains($candidate)) {
        [void]$script:Reserved.Add($candidate)
        return $candidate
    }

    # 目录不拆扩展名：`Foo v1.2` 拆了会变成 `Foo v1 (2).2`
    if ($IsContainer) { $base = $Name; $ext = '' }
    else {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
        $ext = [System.IO.Path]::GetExtension($Name)
    }

    for ($i = 2; $i -le 999; $i++) {
        $candidate = Join-Path $Dir ("{0} ({1}){2}" -f $base, $i, $ext)
        if (-not (Test-Path -LiteralPath $candidate) -and -not $script:Reserved.Contains($candidate)) {
            [void]$script:Reserved.Add($candidate)
            return $candidate
        }
    }
    throw "重名候选超过 999 个：$Name"
}

function Write-Log {
    param([string]$Tag, [string]$From, [string]$To, [string]$Result)
    if ($WhatIfPreference) { return }   # 试算不落日志
    $line = (@($Tag, $From, $To, $Result) -join "`t")
    Add-Content -LiteralPath $Log -Value $line -Encoding utf8
}

# ---------- 判定（预检和落地共用同一套规则） ----------
function Get-MoveIntent {
    param([string]$From, [string]$To)

    if (-not (Test-Path -LiteralPath $From)) { return [pscustomobject]@{ State = 'MISSING' } }
    $allowed = $false
    if (Test-Protected $From) {
        if (Test-Allowed $From) { $allowed = $true }
        else { return [pscustomobject]@{ State = 'PROTECTED' } }
    }

    $item = Get-Item -LiteralPath $From -Force
    $leaf = $item.Name

    if (Test-Path -LiteralPath $To -PathType Container) {
        $destDir = $To
        $destName = $leaf
    }
    else {
        $destDir = [System.IO.Path]::GetDirectoryName($To)
        $destName = [System.IO.Path]::GetFileName($To)
        if ([string]::IsNullOrWhiteSpace($destDir)) { return [pscustomobject]@{ State = 'BADPLAN' } }
    }

    if (-not (Test-Path -LiteralPath $destDir)) {
        return [pscustomobject]@{ State = 'NO_DESTDIR'; DestDir = $destDir }
    }

    $srcDir = [System.IO.Path]::GetDirectoryName($From)
    if ($srcDir -and $srcDir.TrimEnd('\') -eq $destDir.TrimEnd('\') -and $destName -eq $leaf) {
        return [pscustomobject]@{ State = 'SAME' }
    }

    # 目录移到自己内部会无限嵌套
    if ($item.PSIsContainer) {
        $srcFull = $item.FullName.TrimEnd('\')
        $dstFull = [System.IO.Path]::GetFullPath((Join-Path $destDir $destName)).TrimEnd('\')
        if ($dstFull.StartsWith($srcFull + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ State = 'INTO_SELF' }
        }
    }

    return [pscustomobject]@{
        State       = 'OK'
        DestDir     = $destDir
        DestName    = $destName
        Leaf        = $leaf
        IsContainer = $item.PSIsContainer
        Allowed     = $allowed
    }
}

function DoMove {
    param([string]$From, [string]$To, [string]$Tag = 'move')

    $intent = Get-MoveIntent -From $From -To $To

    switch ($intent.State) {
        'MISSING' {
            Write-Host "  缺源  $From" -ForegroundColor DarkYellow
            Write-Log $Tag $From '' 'MISSING'; return
        }
        'PROTECTED' {
            Write-Host "  受保护，拒绝移动  $From" -ForegroundColor Magenta
            Write-Log $Tag $From '' 'PROTECTED'; return
        }
        'NO_DESTDIR' {
            Write-Host "  缺目标目录  $($intent.DestDir)" -ForegroundColor DarkYellow
            Write-Log $Tag $From '' 'NO_DESTDIR'; return
        }
        'INTO_SELF' {
            Write-Host "  目标在源目录内部  $To" -ForegroundColor DarkYellow
            Write-Log $Tag $From '' 'INTO_SELF'; return
        }
        'BADPLAN' {
            Write-Host "  目标无法解析  $To" -ForegroundColor DarkYellow
            Write-Log $Tag $From '' 'BADPLAN'; return
        }
        'SAME' {
            Write-Host "  原地不动  $From" -ForegroundColor DarkGray
            Write-Log $Tag $From $From 'SAME'; return
        }
    }

    $final = Get-UniquePath -Dir $intent.DestDir -Name $intent.DestName -IsContainer:$intent.IsContainer

    if ($PSCmdlet.ShouldProcess($From, "移动到 $final")) {
        Move-Item -LiteralPath $From -Destination $final
        if ($intent.Allowed) {
            Write-Host "  放行移动（原本受保护）  $($intent.Leaf) -> $($intent.DestDir)" -ForegroundColor Yellow
            Write-Log $Tag $From $final 'OVERRIDDEN'
        }
        else {
            Write-Host "  OK  $($intent.Leaf) -> $($intent.DestDir)" -ForegroundColor Green
            Write-Log $Tag $From $final 'OK'
        }
    }
    else {
        $mark = if ($intent.Allowed) { '[试算·放行]' } else { '[试算]' }
        Write-Host "  $mark $($intent.Leaf) -> $final" -ForegroundColor Cyan
    }
}

# ---------- 主流程 ----------
if (-not (Test-Path -LiteralPath $Plan)) { throw "计划文件不存在：$Plan" }
if ($Protected) { Add-ProtectedFile -Path $Protected }

$rows = Import-Csv -LiteralPath $Plan -Delimiter "`t" -Header 'Tag', 'From', 'To'
$total = @($rows).Count

# --- 预检：只读，先算清楚这一批的成色 ---
$stat = @{}
$issues = [System.Collections.Generic.List[string]]::new()
foreach ($r in $rows) {
    if ([string]::IsNullOrWhiteSpace($r.From)) { continue }
    $it = Get-MoveIntent -From $r.From.Trim() -To $r.To.Trim()
    $prev = if ($stat.ContainsKey($it.State)) { $stat[$it.State] } else { 0 }
    $stat[$it.State] = $prev + 1
    if ($it.State -in 'MISSING', 'NO_DESTDIR', 'INTO_SELF', 'BADPLAN') {
        $detail = if ($it.State -eq 'NO_DESTDIR') { "  (缺 $($it.DestDir))" } else { '' }
        # 方法调用里的 -f 必须整体括号包住，否则逗号会被当成参数分隔
        $issues.Add(("[{0}] {1}{2}" -f $it.State, $r.From, $detail))
    }
}

Write-Host ''
Write-Host '=== 预检 ===' -ForegroundColor Cyan
$parts = foreach ($k in 'OK', 'SAME', 'PROTECTED', 'MISSING', 'NO_DESTDIR', 'INTO_SELF', 'BADPLAN') {
    if ($stat.ContainsKey($k)) { "$k $($stat[$k])" }
}
Write-Host ("计划 {0} 条  " -f $total) -NoNewline
Write-Host ($parts -join '  ')
if ($issues.Count -gt 0) {
    Write-Host ("有 {0} 条需要先看：" -f $issues.Count) -ForegroundColor Yellow
    foreach ($line in ($issues | Select-Object -First 20)) { Write-Host "  $line" -ForegroundColor Yellow }
    if ($issues.Count -gt 20) { Write-Host ("  …… 另有 {0} 条" -f ($issues.Count - 20)) -ForegroundColor Yellow }
}

if ($Strict -and $issues.Count -gt 0) {
    throw ("预检发现 {0} 条问题，-Strict 模式中止，未移动任何文件" -f $issues.Count)
}

# 只有真要落地时才建日志：试算和中止都不碰它
if (-not $WhatIfPreference -and -not (Test-Path -LiteralPath $Log)) {
    [System.IO.File]::WriteAllText($Log, "Tag`tFrom`tTo`tResult`n", (New-Object System.Text.UTF8Encoding($false)))
}

# --- 落地 ---
$i = 0
foreach ($r in $rows) {
    $i++
    if ([string]::IsNullOrWhiteSpace($r.From)) { continue }
    Write-Host ("[{0}/{1}] {2}" -f $i, $total, $r.Tag) -ForegroundColor Cyan
    DoMove -From $r.From.Trim() -To $r.To.Trim() -Tag $r.Tag.Trim()
}

Write-Host ''
if ($WhatIfPreference) {
    Write-Host '试算结束，未移动任何文件、未写日志。去掉 -WhatIf 再跑一遍即落地。' -ForegroundColor Cyan
}
else {
    Write-Host "完成。日志：$Log" -ForegroundColor Green
    $outDir = Split-Path -Parent $Log
    if (-not $outDir) { $outDir = '.' }
    Write-Host ("接着跑：.\New-UndoScript.ps1 -Log `"$Log`" -OutDir `"$outDir`" -Round 1") -ForegroundColor Gray
}
