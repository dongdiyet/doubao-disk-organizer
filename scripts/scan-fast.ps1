<#
.SYNOPSIS
    目录体积快扫：逐目录跑 robocopy 只读试算，边算边落盘。

.DESCRIPTION
    用 robocopy /L 数体积，比 Get-ChildItem -Recurse 快一个数量级（实测 14,192 文件 / 2.54GB：
    robocopy 6.56 秒，.NET 枚举 10.44 秒，Get-ChildItem 全盘 20 分钟无输出）。

    关于并行：曾经用 ForEach-Object -Parallel 开 8 路同时数，实测 47 个目录
    并行 6.2 秒 vs 串行 5.4 秒——同一块盘上并行反而更慢，瓶颈是元数据 I/O 队列而不是进程数。
    所以默认 -Throttle 1 走串行；只有目录分布在不同物理盘（如 C: 与 D: 各一半）时才值得开到 2。

    汇总行解析要同时认中英文：中文 Windows 上 robocopy 打印的是「字节：」「文件：」，
    只写 'Bytes' 会让每一行都变成 0。

.PARAMETER Paths
    要统计的目录列表。

.PARAMETER OutFile
    CSV 输出路径（UTF-8 无 BOM），列：Path,Files,Bytes,GB,Seconds,Method

.PARAMETER Throttle
    并行度，默认 1（串行，实测最快）。跨物理盘时可设 2。

.EXAMPLE
    .\scan-fast.ps1 -Paths (Get-ChildItem D:\ -Directory).FullName -OutFile D:\scan.csv
    .\scan-fast.ps1 -Paths 'C:\Users','C:\Program Files' -OutFile C:\scan.csv
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Paths,
    [Parameter(Mandatory)][string]$OutFile,
    [int]$Throttle = 1
)

$ErrorActionPreference = 'Continue'

$outDir = Split-Path -Parent $OutFile
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($OutFile, "Path,Files,Bytes,GB,Seconds,Method`r`n", $enc)

function Measure-One {
    param([string]$p)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $files = 0
    $bytes = [int64]0
    $method = 'robocopy'
    if (Get-Command robocopy -ErrorAction SilentlyContinue) {
        $o = & robocopy $p NULL /L /S /XJ /NJH /BYTES /FP /NC /NDL /NFL /R:0 /W:0 2>$null
        foreach ($line in $o) {
            if ($line -match '^\s*(?:Files|文件)\s*[:：]\s+(\d+)') { $files = [int]$Matches[1] }
            if ($line -match '^\s*(?:Bytes|字节)\s*[:：]\s+(\d+)') { $bytes = [int64]$Matches[1] }
        }
    }
    else {
        $method = 'dotnet'
        $opt = [System.IO.EnumerationOptions]::new()
        $opt.RecurseSubdirectories = $true
        $opt.IgnoreInaccessible = $true
        $opt.AttributesToSkip = [System.IO.FileAttributes]::ReparsePoint
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($p, '*', $opt)) {
                $files++
                try { $bytes += ([System.IO.FileInfo]$f).Length } catch { }
            }
        }
        catch { }
    }
    $sw.Stop()
    [pscustomobject]@{
        Path    = $p
        Files   = $files
        Bytes   = $bytes
        GB      = [math]::Round($bytes / 1GB, 2)
        Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        Method  = $method
    }
}

$swAll = [System.Diagnostics.Stopwatch]::StartNew()
$total = @($Paths).Count
$done = 0
$acc = [int64]0

if ($Throttle -le 1) {
    foreach ($p in $Paths) {
        $r = Measure-One -p $p
        $done++
        $acc += $r.Bytes
        $line = '"{0}",{1},{2},{3},{4},{5}' -f $r.Path, $r.Files, $r.Bytes, $r.GB, $r.Seconds, $r.Method
        [System.IO.File]::AppendAllText($OutFile, $line + "`r`n", $enc)
        Write-Host ("[{0}/{1}] {2,-56} {3,8:N2} GB  {4,4:N1}s" -f $done, $total, $r.Path, $r.GB, $r.Seconds)
    }
}
else {
    $results = $Paths | ForEach-Object -ThrottleLimit $Throttle -Parallel {
        $p = $_
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $files = 0
        $bytes = [int64]0
        $method = 'robocopy'
        if (Get-Command robocopy -ErrorAction SilentlyContinue) {
            $o = & robocopy $p NULL /L /S /XJ /NJH /BYTES /FP /NC /NDL /NFL /R:0 /W:0 2>$null
            foreach ($line in $o) {
                if ($line -match '^\s*(?:Files|文件)\s*[:：]\s+(\d+)') { $files = [int]$Matches[1] }
                if ($line -match '^\s*(?:Bytes|字节)\s*[:：]\s+(\d+)') { $bytes = [int64]$Matches[1] }
            }
        }
        $sw.Stop()
        [pscustomobject]@{
            Path    = $p
            Files   = $files
            Bytes   = $bytes
            GB      = [math]::Round($bytes / 1GB, 2)
            Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            Method  = $method
        }
    }
    foreach ($r in $results) {
        $done++
        $acc += $r.Bytes
        $line = '"{0}",{1},{2},{3},{4},{5}' -f $r.Path, $r.Files, $r.Bytes, $r.GB, $r.Seconds, $r.Method
        [System.IO.File]::AppendAllText($OutFile, $line + "`r`n", $enc)
        Write-Host ("[{0}/{1}] {2,-56} {3,8:N2} GB  {4,4:N1}s" -f $done, $total, $r.Path, $r.GB, $r.Seconds)
    }
}

$swAll.Stop()
Write-Host ''
Write-Host ("完成 {0} 个目录，合计 {1} GB，总耗时 {2} 秒（并行度 {3}）" -f $total, [math]::Round($acc / 1GB, 2), [math]::Round($swAll.Elapsed.TotalSeconds, 1), $Throttle) -ForegroundColor Green
Write-Host ("结果：{0}" -f $OutFile) -ForegroundColor Gray
