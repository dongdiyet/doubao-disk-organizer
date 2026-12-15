<#
.SYNOPSIS
    把 Sort-Files.ps1 的日志转成「移动记录 CSV」和「一键撤销脚本」。

.DESCRIPTION
    读日志 TSV（Tag/From/To/Result），只取 Result=OK 的行：
      - 生成 CSV：序号/环节/原路径/新路径（给人看、给 Excel 存档）
      - 生成撤销 ps1：按相反顺序逐条搬回，自动重建被清空的父目录
    撤销脚本生成后用 PowerShell 解析器校验语法，错误数必须为 0。

.EXAMPLE
    .\New-UndoScript.ps1 -Log D:\moves.tsv -OutDir D:\ -Round 1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Log,
    [Parameter(Mandatory)][string]$OutDir,
    [string]$Round = '1',
    [string]$Title = '磁盘整理'
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Log)) { throw "日志不存在：$Log" }
if (-not (Test-Path -LiteralPath $OutDir)) { throw "输出目录不存在：$OutDir" }

$rows = Import-Csv -LiteralPath $Log -Delimiter "`t" |
    Where-Object { $_.Result -in @('OK', 'OVERRIDDEN') -and $_.From -and $_.To }

if (-not $rows) { throw '日志里没有 Result=OK 的记录' }

# ---------- CSV ----------
$i = 0
$records = foreach ($r in $rows) {
    $i++
    [pscustomobject]@{
        '序号'   = $i
        '环节'   = $r.Tag
        '原路径' = $r.From
        '新路径' = $r.To
    }
}
$csvPath = Join-Path $OutDir ("{0}_第{1}轮_记录.csv" -f $Title, $Round)
$records | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8BOM

# ---------- 撤销脚本 ----------
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine(("# {0} 第{1}轮 撤销还原" -f $Title, $Round))
[void]$sb.AppendLine('# 用法：右键「使用 PowerShell 运行」，或 pwsh -File 本文件')
[void]$sb.AppendLine('$ErrorActionPreference = ''Continue''')
[void]$sb.AppendLine('$ok = 0; $skip = 0')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('function UndoMove($from, $to) {')
[void]$sb.AppendLine('    if (-not (Test-Path -LiteralPath $to)) {')
[void]$sb.AppendLine('        Write-Host "缺失  $to" -ForegroundColor DarkYellow')
[void]$sb.AppendLine('        $script:skip++; return')
[void]$sb.AppendLine('    }')
[void]$sb.AppendLine('    $parent = [System.IO.Path]::GetDirectoryName($from)')
[void]$sb.AppendLine('    if (-not (Test-Path -LiteralPath $parent)) {')
[void]$sb.AppendLine('        New-Item -ItemType Directory -Path $parent -Force | Out-Null')
[void]$sb.AppendLine('    }')
[void]$sb.AppendLine('    $target = Join-Path $parent ([System.IO.Path]::GetFileName($from))')
[void]$sb.AppendLine('    if (Test-Path -LiteralPath $target) {')
[void]$sb.AppendLine('        Write-Host "已存在，跳过  $target" -ForegroundColor Yellow')
[void]$sb.AppendLine('        $script:skip++; return')
[void]$sb.AppendLine('    }')
[void]$sb.AppendLine('    Move-Item -LiteralPath $to -Destination $target')
[void]$sb.AppendLine('    Write-Host "还原  $target"')
[void]$sb.AppendLine('    $script:ok++')
[void]$sb.AppendLine('}')
[void]$sb.AppendLine('')

# 逆序，先撤后移动的，避免目录嵌套导致的顺序问题
[array]$rev = @($records)
[array]::Reverse($rev)
foreach ($r in $rev) {
    $f = $r.'原路径'.Replace("'", "''")
    $t = $r.'新路径'.Replace("'", "''")
    [void]$sb.AppendLine("UndoMove '$f' '$t'")
}

[void]$sb.AppendLine('')
[void]$sb.AppendLine('Write-Host ""')
[void]$sb.AppendLine('Write-Host "完成：还原 $ok 项，跳过 $skip 项" -ForegroundColor Green')
# 从管道或计划任务里调用时没有交互控制台，Read-Host 会直接报错
[void]$sb.AppendLine('if (-not [Console]::IsInputRedirected) { Read-Host "按回车退出" }')

$ps1Path = Join-Path $OutDir ("{0}_第{1}轮撤销还原.ps1" -f $Title, $Round)
[System.IO.File]::WriteAllText($ps1Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))

# ---------- 语法自检 ----------
$errs = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($ps1Path, [ref]$null, [ref]$errs)
$errCount = if ($errs) { @($errs).Count } else { 0 }

Write-Host ("CSV   {0} 条 -> {1}" -f @($records).Count, $csvPath) -ForegroundColor Green
Write-Host ("撤销  {0}" -f $ps1Path) -ForegroundColor Green
Write-Host ("语法错误 {0}" -f $errCount) -ForegroundColor $(if ($errCount) { 'Red' } else { 'Green' })
