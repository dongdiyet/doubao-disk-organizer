<#
.SYNOPSIS
    按计划文件批量移动文件/目录，全程记日志，可无损撤销。

.DESCRIPTION
    计划文件为 UTF-8 TSV，每行三列、无表头：
        Tag <TAB> From <TAB> To
    To 指向已存在的目录时，用源文件名落到该目录下；
    To 指向不存在的路径时，视为完整目标路径（可借此改名）。

    每次移动都写进日志 TSV（Tag/From/To/Result），From 是移动前的真实路径，
    To 是移动后的真实路径（含自动加的 " (2)" 后缀）。
    New-UndoScript.ps1 读这份日志即可生成还原脚本。

.EXAMPLE
    .\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv
    .\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -WhatIf   # 只演算不落地
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)][string]$Plan,
    [Parameter(Mandatory)][string]$Log
)
# -WhatIf 由 CmdletBinding(SupportsShouldProcess) 自动提供，不要再手动声明同名参数

$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Tag, [string]$From, [string]$To, [string]$Result)
    $line = (@($Tag, $From, $To, $Result) -join "`t")
    Add-Content -LiteralPath $Log -Value $line -Encoding utf8
}

function Get-UniquePath {
    param([string]$Dir, [string]$Name)
    $candidate = Join-Path $Dir $Name
    if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    $ext = [System.IO.Path]::GetExtension($Name)
    for ($i = 2; $i -le 999; $i++) {
        $candidate = Join-Path $Dir ("{0} ({1}){2}" -f $base, $i, $ext)
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    throw "重名候选超过 999 个：$Name"
}

function DoMove {
    param([string]$From, [string]$To, [string]$Tag = 'move')

    # 1. 源必须存在
    if (-not (Test-Path -LiteralPath $From)) {
        Write-Host "  缺源  $From" -ForegroundColor DarkYellow
        Write-Log $Tag $From '' 'MISSING'
        return
    }

    $item = Get-Item -LiteralPath $From -Force
    $leaf = $item.Name

    # 2. 解析目标目录与名称
    if (Test-Path -LiteralPath $To -PathType Container) {
        $destDir = $To
        $destName = $leaf
    }
    else {
        $destDir = [System.IO.Path]::GetDirectoryName($To)
        $destName = [System.IO.Path]::GetFileName($To)
        if ([string]::IsNullOrWhiteSpace($destDir)) {
            throw "目标路径没有父目录：$To"
        }
    }

    # 3. 目标父目录必须存在（不自动创建，避免路径写错时到处建空壳）
    if (-not (Test-Path -LiteralPath $destDir)) {
        Write-Host "  缺目标目录  $destDir" -ForegroundColor DarkYellow
        Write-Log $Tag $From '' 'NO_DESTDIR'
        return
    }

    # 4. 源父目录 == 目标目录时是原地打转，跳过
    $srcDir = [System.IO.Path]::GetDirectoryName($From)
    if ($srcDir.TrimEnd('\') -eq $destDir.TrimEnd('\') -and $destName -eq $leaf) {
        Write-Host "  原地不动  $From" -ForegroundColor DarkGray
        Write-Log $Tag $From $From 'SAME'
        return
    }

    # 5. 重名自动加序号
    $final = Get-UniquePath -Dir $destDir -Name $destName

    if ($PSCmdlet.ShouldProcess($From, "移动到 $final")) {
        Move-Item -LiteralPath $From -Destination $final
        Write-Host "  OK  $leaf -> $destDir" -ForegroundColor Green
        Write-Log $Tag $From $final 'OK'
    }
    else {
        Write-Host "  [试算] $leaf -> $final" -ForegroundColor Cyan
    }
}

# ---------- 主流程 ----------
if (-not (Test-Path -LiteralPath $Plan)) { throw "计划文件不存在：$Plan" }

# 日志首行写表头，方便 Excel 直接打开
if (-not (Test-Path -LiteralPath $Log)) {
    Set-Content -LiteralPath $Log -Value ("Tag`tFrom`tTo`tResult") -Encoding utf8
}

$rows = Import-Csv -LiteralPath $Plan -Delimiter "`t" -Header 'Tag', 'From', 'To'
$total = @($rows).Count
$i = 0

foreach ($r in $rows) {
    $i++
    if ([string]::IsNullOrWhiteSpace($r.From)) { continue }
    Write-Host ("[{0}/{1}] {2}" -f $i, $total, $r.Tag) -ForegroundColor Cyan
    DoMove -From $r.From.Trim() -To $r.To.Trim() -Tag $r.Tag.Trim()
}

Write-Host ""
Write-Host "完成。日志：$Log" -ForegroundColor Green
Write-Host "接着跑：.\New-UndoScript.ps1 -Log `"$Log`" -OutDir (Split-Path $Log -Parent)" -ForegroundColor Gray
