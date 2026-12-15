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

.PARAMETER AlsoScan
    额外参与"跨盘重复安装"比对的盘根，可给多个。同一软件在两个盘各装一份是
    常见的空间浪费，不给这个参数就查不出来。

.EXAMPLE
    .\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md

.EXAMPLE
    # 检查 C 盘，同时比对 D 盘有没有同名程序目录
    .\scan.ps1 -Root C:\ -AlsoScan D:\ -OutFile C盘体检.md
#>
[CmdletBinding()]
param(
    [string]$Root = 'D:\',
    [string]$OutFile,
    [int]$Top = 30,
    [string]$Protected,
    [string[]]$AlsoScan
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
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return '{0:N0} B' -f $Bytes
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

# 目录体积：.NET 枚举，比 Get-ChildItem 递归快一个量级，且不产生 PSObject
function Get-DirStat {
    param([string]$Path)
    $opt = [System.IO.EnumerationOptions]::new()
    $opt.RecurseSubdirectories = $true
    $opt.IgnoreInaccessible = $true
    $opt.AttributesToSkip = [System.IO.FileAttributes]::ReparsePoint
    $n = 0; $b = [int64]0
    try {
        foreach ($f in [System.IO.Directory]::EnumerateFiles($Path, '*', $opt)) {
            $n++
            try { $b += ([System.IO.FileInfo]$f).Length } catch { }
        }
    } catch { }
    return [pscustomobject]@{ Files = $n; Bytes = $b }
}

# 一个盘上"可能装着某个程序"的目录：盘根一级目录 + Program Files / Programs 下的一级子目录
function Get-ProgramDirCandidate {
    param([string]$DriveRoot)
    $skip = @('Windows', 'ProgramData', 'Users', '$RECYCLE.BIN', 'System Volume Information',
        'Config.Msi', 'Recovery', 'MSOCache', 'PerfLogs', '$WINDOWS.~BT', '$Windows.~WS')
    $out = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $DriveRoot -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($skip -contains $d.Name) { continue }
        if ($d.Name -in @('Program Files', 'Program Files (x86)', 'Programs')) {
            foreach ($s in @(Get-ChildItem -LiteralPath $d.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
                $out += [pscustomobject]@{ Drive = $DriveRoot; Path = $s.FullName; Name = $s.Name }
            }
            continue
        }
        $out += [pscustomobject]@{ Drive = $DriveRoot; Path = $d.FullName; Name = $d.Name }
    }
    return $out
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
[void]$sb.AppendLine(('- 临时目录（TEMP）：`{0}`' -f $env:TEMP))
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

[void]$sb.AppendLine('## 七、零字节与残缺文件')
[void]$sb.AppendLine('')
$zero = @($files | Where-Object { $_.Length -eq 0 })
$damaged = @()
$cross = @()
if ($zero.Count -eq 0) {
    [void]$sb.AppendLine('没有零字节文件。')
} else {
    $normalClan = @{}
    foreach ($f in ($files | Where-Object { $_.Length -gt 0 })) { $normalClan[(Get-ClanKey $f.Name)] = $true }
    $bigExt = '(?i)^\.(iso|vhd|vhdx|vmdk|wim|esd|zip|7z|rar|tar|gz|exe|msi|msix|appx|apk|ipa|mp4|mkv|avi|psd|dng)$'

    $damaged = @($zero | Where-Object {
            $normalClan.ContainsKey((Get-ClanKey $_.Name)) -or ($_.Extension -match $bigExt)
        })

    if ($damaged.Count -gt 0) {
        [void]$sb.AppendLine(('**{0} 个零字节文件属于"该有内容却没有"，优先怀疑搬移/下载中断。**' -f $damaged.Count))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| 文件 | 位置 | 同族正常副本 |')
        [void]$sb.AppendLine('|---|---|---:|')
        foreach ($z in ($damaged | Select-Object -First $Top)) {
            $k = Get-ClanKey $z.Name
            $sib = @($files | Where-Object { $_.Length -gt 0 -and (Get-ClanKey $_.Name) -eq $k })
            $sibText = if ($sib.Count -gt 0) {
                '{0} 个，最大 {1}' -f $sib.Count, (Format-Size (($sib | Measure-Object Length -Maximum).Maximum))
            } else { '无' }
            $rel = $z.FullName.Substring($Root.Length).TrimStart('\')
            [void]$sb.AppendLine(('| `{0}` | `{1}` | {2} |' -f $z.Name, $rel, $sibText))
        }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 零字节不等于可以删：它可能是"唯一副本但已损坏"。确认损坏后进 `16_待删除`，不要直接删。')
    } else {
        [void]$sb.AppendLine(('共 {0} 个零字节文件，都是正常占位文件（`Thumbs.db`、锁文件、空日志等），不需要处理。' -f $zero.Count))
    }
    if ($zero.Count -gt $damaged.Count) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine(('另有 {0} 个零字节文件未见异常。' -f ($zero.Count - $damaged.Count)))
    }
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 八、跨盘重复安装')
[void]$sb.AppendLine('')
if (-not $AlsoScan) {
    [void]$sb.AppendLine('未启用跨盘比对。**同一软件在两个盘各装一份是最容易漏掉的一类浪费**——两份目录名字往往不同（`C:\图吧工具箱` 与 `D:\Program Files\图吧工具箱`），按顶层目录体积排名根本看不出来。')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('```powershell')
    [void]$sb.AppendLine('.\scripts\scan.ps1 -Root C:\ -AlsoScan D:\ -OutFile C盘体检.md')
    [void]$sb.AppendLine('```')
} else {
    $roots = @($Root) + @($AlsoScan | ForEach-Object { if (Test-Path -LiteralPath $_) { (Resolve-Path -LiteralPath $_).Path } })
    $cands = @()
    foreach ($r in $roots) { $cands += Get-ProgramDirCandidate -DriveRoot $r }

    $byKey = @{}
    foreach ($c in $cands) {
        $k = Get-ClanKey $c.Name
        if (-not $k) { continue }
        if (-not $byKey.ContainsKey($k)) { $byKey[$k] = @() }
        $byKey[$k] += $c
    }
    $cross = @($byKey.GetEnumerator() | Where-Object {
            @($_.Value | Select-Object -ExpandProperty Drive -Unique).Count -gt 1
        } | Sort-Object Key)

    if ($cross.Count -eq 0) {
        [void]$sb.AppendLine(('比对了 {0} 个盘，没有发现跨盘同名的程序目录。' -f $roots.Count))
    } else {
        [void]$sb.AppendLine(('比对了 {0} 个盘，发现 **{1} 组同名程序目录**。体积接近的多半是完全重复，删掉一份即可；体积差很多的可能是"一个装程序、一个存数据"，要分开看。' -f $roots.Count, $cross.Count))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| 程序 | 路径 | 文件数 | 体积 |')
        [void]$sb.AppendLine('|---|---|---:|---:|')
        foreach ($g in $cross) {
            foreach ($c in $g.Value) {
                $st = Get-DirStat -Path $c.Path
                [void]$sb.AppendLine(('| `{0}` | `{1}` | {2:N0} | {3} |' -f $c.Name, $c.Path, $st.Files, (Format-Size $st.Bytes)))
            }
        }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('**留哪一份，按这个顺序查证据，不要凭"在 Program Files 里就是正版"猜：**')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('1. 注册表卸载表 `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*` 与 `WOW6432Node` 下同名项的 `InstallLocation` / `UninstallString` 指向哪份。')
        [void]$sb.AppendLine('2. 桌面与开始菜单快捷方式（`.lnk`）的 `TargetPath` 指向哪份。')
        [void]$sb.AppendLine('3. 目录内 `unins000.dat`、配置文件里的绝对路径。')
        [void]$sb.AppendLine('4. 两份的最后修改时间——还在用的那份更新。')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 一条都没有记录（卸载表里查不到、快捷方式也删了）说明两份都是"裸拷贝"，这时体积与文件数完全一致即可判完全重复，留一份、另一份进 `16_待删除`。')
    }
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 九、下一步')
[void]$sb.AppendLine('')
if ($damaged.Count -gt 0) { [void]$sb.AppendLine(('- **{0} 个零字节文件疑似搬移中断**，先确认原件是否还在别处，不要当垃圾清掉。' -f $damaged.Count)) }
if (@($cross).Count -gt 0) { [void]$sb.AppendLine(('- **{0} 组程序在两个盘各有一份**，查注册表与快捷方式定哪份在用，删掉另一份。' -f @($cross).Count)) }
if ($loose.Count -gt 0) { [void]$sb.AppendLine(('- 根目录还有 {0} 个散落文件，先给它们定归属。' -f $loose.Count)) }
if ($archives.Count -gt 0) { [void]$sb.AppendLine(('- {0} 个孤立压缩包待配对，先按同族分组再决定去向。' -f $archives.Count)) }
if (@($clanDup).Count -gt 0) { [void]$sb.AppendLine(('- {0} 个程序族有多个版本的包，应合并到同一文件夹。' -f @($clanDup).Count)) }
if (@($sizeBucket).Count -gt 0) { [void]$sb.AppendLine(('- {0} 组同大小文件可进一步查重，最大的一组单个 {1}。' -f @($sizeBucket).Count, (Format-Size ([int64]$sizeBucket[0].Name)))) }
if ($emptyDirs.Count -gt 0) { [void]$sb.AppendLine(('- {0} 个空目录，确认后可删。' -f $emptyDirs.Count)) }
[void]$sb.AppendLine('')
[void]$sb.AppendLine('确认结构后，按 SKILL.md 的八步流程分批执行；每一批都用 `Sort-Files.ps1` 记日志、`New-UndoScript.ps1` 生成撤销脚本。')

$text = $sb.ToString()

if ($OutFile) {
    $parent = [System.IO.Path]::GetDirectoryName($OutFile)
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [System.IO.File]::WriteAllText($OutFile, $text, (New-Object System.Text.UTF8Encoding($true)))
    Write-Host "报告已写入 $OutFile" -ForegroundColor Green
} else {
    Write-Output $text
}
