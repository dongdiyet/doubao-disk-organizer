<#
.SYNOPSIS
    磁盘体检：只读扫描，不做任何修改，输出一份 Markdown 报告。

.DESCRIPTION
    整理之前先跑这个，把"盘里到底有什么"变成一张能看的表。
    全部操作只读，不创建、不移动、不删除任何文件（除了 -OutFile 指定的报告本身）。

.PARAMETER Root
    要体检的盘符或目录，默认 D:\

.PARAMETER OutFile
    报告输出路径。省略则直接打印到控制台。

.PARAMETER Top
    各类清单只列前 N 条，默认 30。

.PARAMETER Protected
    保护清单文件，一行一个路径前缀。报告开头会列出本次不会动的路径。

.EXAMPLE
    .\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md
    .\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md -Protected protected.txt
#>
[CmdletBinding()]
param(
    [string]$Root = 'D:\',
    [string]$OutFile,
    [int]$Top = 30,
    [string]$Protected
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Root)) { throw "路径不存在：$Root" }
$Root = (Resolve-Path -LiteralPath $Root).Path

# ---------- 保护清单（与 Sort-Files.ps1 保持一致） ----------
$script:ProtectedNames = [System.Collections.Generic.List[string]]::new()
foreach ($n in @(
        'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users', 'Programs',
        '$RECYCLE.BIN', 'System Volume Information', 'Config.Msi', 'Recovery', 'MSOCache'
    )) { $script:ProtectedNames.Add("任意盘根\$n") }

if ($Protected) {
    if (-not (Test-Path -LiteralPath $Protected)) { throw "保护清单不存在：$Protected" }
    foreach ($line in (Get-Content -LiteralPath $Protected -Encoding utf8)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $script:ProtectedNames.Add($t)
    }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    return '{0:N0} KB' -f ($Bytes / 1KB)
}

# 与 Sort-Files / 配对规则保持一致的族键算法：抹掉版本、位宽、站点前缀后剩下的词
function Get-ClanKey {
    param([string]$Name)
    $s = $Name
    $s = $s -replace '(?i)\.(zip|7z|rar|tar|gz|bz2|xz|iso|cab)$', ''
    $s = $s -replace '(?i)\.part\d+$', ''
    $s = $s -replace '[\[【（(][^\]】）)]*[\]】）)]', ''
    $s = $s -replace '(?i)\bv?\d+(\.\d+)+', ''
    $s = $s -replace '(?<![a-z0-9])\d+', ''
    $s = $s -replace '(?i)\b(x64|x86|win32|win64|windows|win|portable|green|setup|installer|full|mini|lite|beta|alpha|release|repack|cn|zh|chs|en)\b', ''
    $s = $s -replace '[ _\-\s\.\+]', ''
    return $s.ToLower()
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host "正在扫描 $Root ..." -ForegroundColor Cyan

$files = @(Get-ChildItem -LiteralPath $Root -Recurse -Force -File -ErrorAction SilentlyContinue)
$dirs = @(Get-ChildItem -LiteralPath $Root -Recurse -Force -Directory -ErrorAction SilentlyContinue)

Write-Host ("扫描完成：{0:N0} 个文件，{1:N0} 个目录，用时 {2:N0} 秒" -f $files.Count, $dirs.Count, $sw.Elapsed.TotalSeconds) -ForegroundColor Green

# ---------- 统计 ----------
$totalBytes = ($files | Measure-Object Length -Sum).Sum
if (-not $totalBytes) { $totalBytes = 0 }

$vol = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $Root.Substring(0, 2)) -ErrorAction SilentlyContinue

# 一级分类目录（形如 01_xxx）
$groups = $files | Group-Object {
    $rel = $_.FullName.Substring($Root.Length).TrimStart('\')
    if ($rel -match '\\') { ($rel -split '\\')[0] } else { '(根级文件)' }
} | Sort-Object Name

$emptyDirs = @()
$hasChild = @{}
foreach ($f in $files) { $hasChild[[System.IO.Path]::GetDirectoryName($f.FullName)] = $true }
foreach ($d in $dirs) { $hasChild[[System.IO.Path]::GetDirectoryName($d.FullName)] = $true }
foreach ($d in $dirs) { if (-not $hasChild.ContainsKey($d.FullName)) { $emptyDirs += $d.FullName } }

# 孤立压缩包：不在任何 NN_ 分类目录里的压缩包
$archives = @($files | Where-Object {
    $_.Extension -match '(?i)^\.(zip|7z|rar|tar|gz|bz2|xz|iso)$' -and
    $_.FullName.Substring($Root.Length) -notmatch '\\\d\d_' -and
    $_.FullName -notmatch '\\\$RECYCLE\.BIN\\' -and
    $_.FullName -notmatch '\\System Volume Information\\'
})

# 同族压缩包（同一程序有多个版本或多个副本）
$clan = @{}
foreach ($a in $archives) {
    $k = Get-ClanKey $a.Name
    if (-not $clan.ContainsKey($k)) { $clan[$k] = @() }
    $clan[$k] += $a
}
$clanDup = $clan.GetEnumerator() | Where-Object { $_.Value.Count -gt 1 } | Sort-Object { $_.Value.Count } -Descending

# 同大小文件组（复制粘贴式重复的候选，不计算哈希）
$sizeBucket = $files | Group-Object Length | Where-Object { $_.Count -gt 1 -and $_.Name -ne '0' } |
              Sort-Object { [int64]$_.Name * $_.Count } -Descending

# ---------- 生成报告 ----------
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('# 磁盘体检报告')
[void]$sb.AppendLine('')
[void]$sb.AppendLine(('- 扫描路径：`{0}`' -f $Root))
[void]$sb.AppendLine(('- 生成时间：{0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm')))
[void]$sb.AppendLine(('- 规模：{0:N0} 个文件，{1:N0} 个目录，合计 {2}' -f $files.Count, $dirs.Count, (Format-Size $totalBytes)))
if ($vol) {
    [void]$sb.AppendLine(('- 磁盘：总 {0}，可用 {1}，可用率 {2:N1}%' -f (Format-Size $vol.Size), (Format-Size $vol.FreeSpace), (100 * $vol.FreeSpace / $vol.Size)))
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 零、本次不会动的路径')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('移动脚本对这些位置是硬拦截（命中即记 `PROTECTED` 并跳过），不靠人记：')
[void]$sb.AppendLine('')
foreach ($n in $script:ProtectedNames) { [void]$sb.AppendLine(('- `{0}`' -f $n)) }
[void]$sb.AppendLine('')
[void]$sb.AppendLine('> 需要额外保护某个目录（例如相机工程目录），在 `-Protected protected.txt` 里加一行路径前缀。')
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 一、根目录概览')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 一级目录 | 文件数 | 体积 | 体积占比 |')
[void]$sb.AppendLine('|---|---:|---:|---:|')
foreach ($g in $groups) {
    $bytes = ($g.Group | Measure-Object Length -Sum).Sum
    $pct = if ($totalBytes) { 100 * $bytes / $totalBytes } else { 0 }
    [void]$sb.AppendLine(('| `{0}` | {1:N0} | {2} | {3:N1}% |' -f $g.Name, $g.Count, (Format-Size $bytes), $pct))
}
[void]$sb.AppendLine('')

# 回收站单列：它常常是"凭空消失的几个 G"，但删它等于清空回收站，需要用户自己决定
$recycleBytes = ($files | Where-Object { $_.FullName -match '\\\$RECYCLE\.BIN\\' } | Measure-Object Length -Sum).Sum
if ($recycleBytes -gt 0) {
    [void]$sb.AppendLine(('> **回收站里有 {0}。** 清空回收站即可释放，本工具不会碰它。' -f (Format-Size $recycleBytes)))
    [void]$sb.AppendLine('')
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 二、根目录散落文件')
[void]$sb.AppendLine('')
$loose = @($files | Where-Object { $_.DirectoryName.TrimEnd('\') -eq $Root.TrimEnd('\') } |
           Sort-Object Length -Descending)
if ($loose.Count -eq 0) {
    [void]$sb.AppendLine('没有散落在根目录的文件。')
} else {
    [void]$sb.AppendLine(('共 {0} 个。' -f $loose.Count))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| 文件 | 体积 |')
    [void]$sb.AppendLine('|---|---:|')
    foreach ($f in ($loose | Select-Object -First $Top)) {
        [void]$sb.AppendLine(('| `{0}` | {1} |' -f $f.Name, (Format-Size $f.Length)))
    }
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 三、孤立压缩包')
[void]$sb.AppendLine('')
if ($archives.Count -eq 0) {
    [void]$sb.AppendLine('没有游离在分类目录之外的压缩包。')
} else {
    [void]$sb.AppendLine(('共 {0} 个，合计 {1}。' -f $archives.Count, (Format-Size (($archives | Measure-Object Length -Sum).Sum))))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| 压缩包 | 位置 | 体积 | 同族数量 |')
    [void]$sb.AppendLine('|---|---|---:|---:|')
    foreach ($a in ($archives | Sort-Object Length -Descending | Select-Object -First $Top)) {
        $n = $clan[(Get-ClanKey $a.Name)].Count
        $rel = $a.FullName.Substring($Root.Length).TrimStart('\')
        [void]$sb.AppendLine(('| `{0}` | `{1}` | {2} | {3} |' -f $a.Name, $rel, (Format-Size $a.Length), $n))
    }
    if ($clanDup) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('**同族多版本（同一个程序有多个包，应放进同一个文件夹）：**')
        [void]$sb.AppendLine('')
        foreach ($c in ($clanDup | Select-Object -First 15)) {
            $names = ($c.Value | ForEach-Object { $_.FullName.Substring($Root.Length).TrimStart('\') }) -join ' / '
            [void]$sb.AppendLine(('- {0} 个：' -f $c.Value.Count))
            [void]$sb.AppendLine(('  - `{0}`' -f $names))
        }
    }
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 四、同大小文件组（重复候选，未校验哈希）')
[void]$sb.AppendLine('')
if (-not $sizeBucket) {
    [void]$sb.AppendLine('没有大小完全相同的文件组。')
} else {
    [void]$sb.AppendLine(('共 {0} 组。体积越靠前越值得先查。' -f @($sizeBucket).Count))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| 单文件大小 | 个数 | 潜在可回收 |')
    [void]$sb.AppendLine('|---:|---:|---:|')
    foreach ($b in ($sizeBucket | Select-Object -First 15)) {
        $s = [int64]$b.Name
        [void]$sb.AppendLine(('| {0} | {1} | {2} |' -f (Format-Size $s), $b.Count, (Format-Size ($s * ($b.Count - 1)))))
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 同大小不代表同内容。确认重复需要额外算 SHA256，见 references/judgement.md。')
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 五、空目录')
[void]$sb.AppendLine('')
if ($emptyDirs.Count -eq 0) {
    [void]$sb.AppendLine('没有空目录。')
} else {
    [void]$sb.AppendLine(('共 {0} 个。' -f $emptyDirs.Count))
    [void]$sb.AppendLine('')
    foreach ($d in ($emptyDirs | Select-Object -First $Top)) { [void]$sb.AppendLine(('- `{0}`' -f $d)) }
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 六、体积最大的目录')
[void]$sb.AppendLine('')
$dirSize = $files | Group-Object DirectoryName | ForEach-Object {
    [pscustomobject]@{ Dir = $_.Name; Bytes = ($_.Group | Measure-Object Length -Sum).Sum }
} | Sort-Object Bytes -Descending | Select-Object -First 10
[void]$sb.AppendLine('| 目录 | 体积 |')
[void]$sb.AppendLine('|---|---:|')
foreach ($d in $dirSize) { [void]$sb.AppendLine(('| `{0}` | {1} |' -f $d.Dir, (Format-Size $d.Bytes))) }
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 七、下一步')
[void]$sb.AppendLine('')
if ($loose.Count -gt 0) { [void]$sb.AppendLine(('- 根目录还有 {0} 个散落文件，先给它们定归属。' -f $loose.Count)) }
if ($archives.Count -gt 0) { [void]$sb.AppendLine(('- {0} 个孤立压缩包待配对，先按同族分组再决定去向。' -f $archives.Count)) }
if (@($clanDup).Count -gt 0) { [void]$sb.AppendLine(('- {0} 个程序族有多个版本的包，应合并到同一文件夹。' -f @($clanDup).Count)) }
if (@($sizeBucket).Count -gt 0) { [void]$sb.AppendLine(('- {0} 组同大小文件可进一步查重，最大的一组单个 {1}。' -f @($sizeBucket).Count, (Format-Size ([int64]$sizeBucket[0].Name)))) }
if ($emptyDirs.Count -gt 0) { [void]$sb.AppendLine(('- {0} 个空目录，确认后可删。' -f $emptyDirs.Count)) }
[void]$sb.AppendLine('')
[void]$sb.AppendLine('确认结构后，按 SKILL.md 的六步流程分批执行；每一批都用 `Sort-Files.ps1` 记日志、`New-UndoScript.ps1` 生成撤销脚本。')

$text = $sb.ToString()

if ($OutFile) {
    $parent = [System.IO.Path]::GetDirectoryName($OutFile)
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [System.IO.File]::WriteAllText($OutFile, $text, (New-Object System.Text.UTF8Encoding($true)))
    Write-Host "报告已写入 $OutFile" -ForegroundColor Green
} else {
    Write-Output $text
}
