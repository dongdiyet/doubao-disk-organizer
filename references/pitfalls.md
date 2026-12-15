# PowerShell 实操坑与脚本速查

## 一、环境

- Windows 本机通常**禁用 Bash 工具**，一律用 PowerShell 工具（pwsh 7）。
- `$env:TEMP` 不一定在 `AppData\Local\Temp`，本机实测是 `C:\swifttmp`。要读临时文件先 `Write-Output $env:TEMP` 确认真实路径。
- PowerShell 7 支持 `&&`／`||`；PowerShell 5.1 不支持，写脚本时若不确定执行环境，用 `;` 加错误处理代替。

## 二、最容易踩的十个坑

**1. 函数名不能叫 `MV`／`MV2` 之类**
`MV` 与 `Move-Item` 的别名 `mv` 冲突，调用时报 `A positional parameter cannot be found that accepts argument`。改用 `DoMove`、`MoveSafe` 这类不撞别名的名字。

**2. `Split-Path -LiteralPath x -Leaf` 会报参数集错误**
`-LiteralPath` 与 `-Leaf` 属于不同参数集，不能混用。统一改用 .NET：

```powershell
[System.IO.Path]::GetFileName($path)      # 相当于 -Leaf
[System.IO.Path]::GetDirectoryName($path) # 相当于 -Parent
```

**3. `GetFileNameWithoutExtension` 会吃掉带点的目录名**
`Foo.v1.2` 会被当成"文件名 Foo.v1 + 扩展名 .2"。只在后缀确定是 `.zip/.7z/.rar` 时才剥，否则自己写 `-replace '\.(zip|7z|rar)$',''`。

同一个坑在**重名改号**时会改坏真实数据：目录 `Foo v1.2` 若按"base + ` (2)` + ext"拼，会得到 `Foo v1 (2).2`。目录没有扩展名，改名前先判断类型：

```powershell
if ($item.PSIsContainer) { $base = $Name; $ext = '' }
else {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    $ext  = [System.IO.Path]::GetExtension($Name)
}
```

**4. 正则 `(?<![a-z])\d+` 会破坏 `x64`**
`x64` 里 `64` 前面的字符是 `x`，属于 `[a-z]`，于是 `64` 被删，`Foo_x64` 与 `Foo_x86` 变成同一个键，32／64 位被误判成同物。必须写 `(?<![a-z0-9])\d+`。

**5. 用哈希表／List 建索引做配对，命中恒为 0**
十万级文件名下 `@{}` 与 `List` 的键比较会静默失配，且不报错。只能"全量装数组 → 线性 foreach 比较"，或先按首字母分桶再桶内线性比。

**6. 移动前必须判"源父目录 == 目标目录"**
否则 `Move-Item` 会把文件移进自己所在的目录，产生 `a\a\a` 递归或直接报错。防护写法：

```powershell
$srcDir  = [System.IO.Path]::GetDirectoryName($From)
$destDir = [System.IO.Path]::GetDirectoryName($To)
if ($srcDir.TrimEnd('\') -eq $destDir.TrimEnd('\')) { return }   # 原地打转
```

**7. `"$sub:"` 报 "Variable reference is not valid"**
冒号被当成驱动器限定符。改用 `${sub}:` 或 `-f` 格式化。

**8. `Join-Path` 只传一个参数会报错**
需要两个参数：父路径 + 子名。想拼多级就先 `New-Item -ItemType Directory -Force` 再 `Join-Path`。

**9. 长中文清单直接打印会失败**
含中文、emoji、特殊符号的上千行清单打到控制台会触发"当前工具调用失败"。对策：`Out-File` 写到工作目录，再用 `Read` 读回来。

**10. 私人文件名不要进日志回显**
整理包含个人隐私的目录时，不要把具体文件名写进任何输出或日志回显。用"某剧集""2 个视频文件"这类概括表述——日志是会被截图、会被贴到别处的。

## 三、脚本编写细节

**`-WhatIf` 冲突**
用了 `[CmdletBinding(SupportsShouldProcess = $true)]` 就**不要**再声明 `[switch]$WhatIf`，否则报 "A parameter with the name 'WhatIf' was defined multiple times"。`-WhatIf` 由 CmdletBinding 自动提供，配合 `$PSCmdlet.ShouldProcess()` 生效。

**方法参数里的 `-f` 会被逗号切断**
```powershell
$sb.AppendLine("# {0} 第{1}轮" -f $Title, $Round)    # 错：只传了 $Title，{1} 越界
$sb.AppendLine(("# {0} 第{1}轮" -f $Title, $Round))  # 对：整个表达式加括号
```
原因：方法调用中逗号是参数分隔符，`-f` 的右操作数被截断。凡是在方法调用里用 `-f`，外面再套一层括号。

**`-WhatIf` 会连日志写入一起抑制**
`Set-Content`／`Add-Content` 也受 ShouldProcess 影响，试算模式下日志文件不会被创建。这是期望行为，但要知道"试算后日志是空的"不是 bug。

**但 `[System.IO.File]::WriteAllText` 不受 `-WhatIf` 影响**
用它写表头会绕过 -WhatIf，让"试算不写日志"变成假话；而 `-Strict` 中止时也不该留一个只有表头的空日志。两处都显式判断一次：

```powershell
function Write-Log {
    param([string]$Tag, [string]$From, [string]$To, [string]$Result)
    if ($WhatIfPreference) { return }   # 试算不落日志
    ...
}
# 表头放在预检通过之后写
if (-not $WhatIfPreference -and -not (Test-Path -LiteralPath $Log)) {
    [System.IO.File]::WriteAllText($Log, "Tag`tFrom`tTo`tResult`n", (New-Object System.Text.UTF8Encoding($false)))
}
```

**中文脚本存 UTF-8 BOM**
用 `[System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($true)))` 落盘，避免被 Windows PowerShell 5.1 按 GBK 读成乱码。`Export-Csv` 用 `-Encoding utf8BOM`。

**撤销脚本末尾的 `Read-Host` 要加守卫**
双击运行时可看到结果再关窗，是好事。但从管道、计划任务或非交互会话调用时，`Read-Host` 会抛 `PowerShell is in NonInteractive mode` 并把脚本以失败结束（前面的还原其实已经做完了，退出码却是 1）。生成时写成：

```powershell
if (-not [Console]::IsInputRedirected) { Read-Host "按回车退出" }
```

自动化测试要喂空输入：`'' | & pwsh -NoProfile -File undo.ps1`。

**生成后必须校验语法**
```powershell
$errs = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($ps1, [ref]$null, [ref]$errs)
@($errs).Count    # 必须为 0
```

## 四、脚本参数速查

### `Sort-Files.ps1`

| 参数 | 说明 |
|---|---|
| `-Plan` | 计划 TSV，UTF-8，无表头，三列 `Tag/From/To` |
| `-Log` | 日志 TSV，自动写表头 `Tag/From/To/Result`，追加模式 |
| `-Protected` | 保护清单文件，一行一个路径前缀，命中即拒移 |
| `-Allow` | 显式放行**精确路径**（可多条）。仅用于"绿色软件被误放在 `Programs` 下"这类已核实个例；不做通配，日志记 `OVERRIDDEN` |
| `-Strict` | 预检发现问题就中止，一个文件都不动 |
| `-WhatIf` | 试算，不落地、不写日志（CmdletBinding 自动提供） |

执行顺序固定为：保护检查 → 全量预检 → 汇总 → 逐条落地。预检与落地共用同一个判定函数，所以"预检说能成的"和"实际执行"不会两套口径。

`To` 语义：
- 指向**已存在的目录** → 落到该目录下，沿用源文件名
- 指向**不存在的路径** → 视作完整目标路径，可借此改名
- 重名自动加 ` (2)`、` (3)`；目录不拆扩展名

`Result` 取值：

| 码 | 含义 |
|---|---|
| `OK` | 已移动 |
| `SAME` | 源父目录 == 目标目录且同名，原地不动 |
| `PROTECTED` | 命中保护清单，拒绍移动 |
| `MISSING` | 源不存在 |
| `NO_DESTDIR` | 目标父目录不存在（不自动创建） |
| `INTO_SELF` | 目标在源目录内部，会自我嵌套 |
| `BADPLAN` | `To` 只有根路径，解析不出目标名 |

### `New-UndoScript.ps1`

| 参数 | 说明 |
|---|---|
| `-Log` | `Sort-Files.ps1` 产出的日志 |
| `-OutDir` | CSV 与撤销脚本的输出目录 |
| `-Round` | 轮次号，用于文件名，默认 1 |
| `-Title` | 文件名前缀，默认"磁盘整理" |

产出：
- `<Title>_第<Round>轮_记录.csv`（序号／环节／原路径／新路径，UTF-8 BOM）
- `<Title>_第<Round>轮撤销还原.ps1`（逆序还原，自动重建父目录，语法自检）

### `links.ps1`

| 参数 | 说明 |
|---|---|
| `-Roots` | 要扫的快捷方式目录，默认桌面 + 公共桌面 + 两个开始菜单 |
| `-SearchRoot` | REPAIR 时去哪些根目录找同名可执行文件，默认 `D:\`、`C:\` |
| `-Fix` | 真落地：DEAD 入隔离区、REPAIR 改指；不给只出清单 |
| `-Quarantine` | 隔离区，默认 `16_待删除\失效快捷方式` |
| `-PassThru` | 输出逐条明细对象；不加只打印汇总 |

### `scan-fast.ps1`

| 参数 | 说明 |
|---|---|
| `-Paths` | 要统计的目录列表 |
| `-OutFile` | CSV 输出（Path,Files,Bytes,GB,Seconds,Method） |
| `-Throttle` | 并行度，默认 1（串行，实测最快）；跨物理盘才开 2 |

## 五、日志格式

```
Tag<TAB>From<TAB>To<TAB>Result
```

`From` 必须是**移动前**的真实路径，`To` 必须是**移动后**的真实路径（含自动加的序号后缀）。撤销脚本正是靠这一对做逆向操作，任何一个字段写错都会导致还原失败。

## 六、删除与"移到回收站"

用户说"清理到回收站"时，删除方式决定他还能不能找回，不能随便用 `Remove-Item`。

**P/Invoke `SHFileOperation` 会静默失败，返回码 120**

按文档写 `FOF_ALLOWUNDO | FOF_NOCONFIRMATION` 调 `SHFileOperationW`，本机实测：同一批里 `AppData\Local\@xxx-updater` 全部成功，而 `C:\swifttmp` 和 `C:\Windows\SoftwareDistribution\Download` 的每个子项一律返回 `120`、什么都没发生。同一段代码、同一批、成败不一致，很难排查。改用 .NET 封装，稳定：

```powershell
Add-Type -AssemblyName Microsoft.VisualBasic
# 目录
[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($p,
    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,
    [Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException)
# 文件
[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p,
    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
```

**删完必须 `Test-Path` 复核**，不要只信返回码——第二个参数只传两个枚举时没有异常，失败也是静默的。

**系统目录要提权**

`C:\Windows\SoftwareDistribution\Download` 归 SYSTEM，普通会话写入直接 `Access denied`。做法是写一个只干这件事的小脚本，提权跑，结果写文件再读回来（提权进程的 stdout 拿不到）：

```powershell
Start-Process pwsh -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$script`""
```

会弹 UAC，属于用户必须参与的一步；不要指望 `use_default` 或沙箱能绕过。

**回收站有配额，超了就是永久删除**

配额在 `HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\{GUID}\MaxCapacity`（单位 MB）。本机 C 盘 17.5 GB、D 盘 4.8 GB。往回收站扔的总量超过配额时，"移到回收站"会退化成直接删除且不报错。动手前先算：

```powershell
现有回收站占用 + 本次要扔的体积  ≤  该卷配额 ？
```

不满足就先让用户清空回收站，并明确告知"这一步之后不可恢复"。

**移到回收站不等于释放空间**

`Get-Volume` 的可用空间要等清空回收站才涨。清理完必须说清楚这句，否则用户看着"空间没变"会以为清理失败。

**跨盘 `Move-Item` 的删除环节走的是回收站**

本机实测（pwsh 7.6.4，Windows 11）：`Move-Item` 把目录从 C 搬到 D 之后，C 上的源文件不是直接消失，而是被丢进了 `C:\$Recycle.Bin`。验证方法是数 `$I*` 元数据文件：搬一个含 2 个文件的测试目录，条目数正好 +3；`$R*` 是真名哈希，按原名搜不到，别拿"搜不到名字"当没进回收站。

后果很具体：一次搬 22 GB，用户以为 C 盘该多出 22 GB，实际只多出十几 GB，剩下 9 GB 全趴在回收站里。所以跨盘搬完必须做两件事：

1. 用 `Get-ChildItem 'C:\$Recycle.Bin' -Recurse -File -Force | Measure-Object Length -Sum` 报一次回收站体积，明确告诉用户"再清空回收站还能多出 X GB"。
2. 不要自作主张清空回收站——那是不可恢复的一步，等用户点头。

顺带一个诊断技巧：空间账对不上时，先查回收站和 `System Volume Information`（卷影副本），这两个是最常见的"凭空多出来的几十 GB"。

**清理临时目录前先认路**

本机 `TEMP`/`TMP` 指向 `C:\swifttmp`（不是默认的 `AppData\Local\Temp`）。这种被重定向到根目录的 TEMP 目录，扫出来像"某个安装包遗留的 3 GB 垃圾"，实际上它一直在用、会持续再生。动手前 `$env:TEMP` 确认一次，晚上清理时还会遇到自己被占用的临时文件，跳过即可，别追着删。

## 七、扫描性能：别用 Get-ChildItem 全盘递归

`Get-ChildItem -Recurse -File -Force` 在 250 GB 的系统盘上跑了 20 分钟没出第一张表，单进程 CPU 吃到 900 秒、内存 400 MB。两种快法：

**单目录统计用 robocopy**（快一个量级，只读试算）：

```powershell
& robocopy $p NULL /L /S /XJ /NJH /BYTES /FP /NC /NDL /NFL /R:0 /W:0 |
    Select-String 'Bytes|Files'
```

**脚本里要精确数字用 .NET 枚举**（不产生 PSObject，边界处理干净）：

```powershell
$opt = [System.IO.EnumerationOptions]::new()
$opt.RecurseSubdirectories = $true
$opt.IgnoreInaccessible    = $true
$opt.AttributesToSkip      = [System.IO.FileAttributes]::ReparsePoint
$n = 0; $b = [int64]0
foreach ($f in [System.IO.Directory]::EnumerateFiles($p, '*', $opt)) {
    $n++
    try { $b += ([System.IO.FileInfo]$f).Length } catch { }
}
```

两点注意：

- `robocopy` 不一定在 PATH 上，有的会话里直接报 `not recognized`。要么先检测一次，要么就用上面的 .NET 写法，别两者混着依赖。
- 全盘扫描要跑很久时放后台（`run_in_background`），并且**每算完一个目录就落盘**，不要等全部算完才写——中途被打断就全白干。

## Remove-Item 报 Access denied、但 .NET 能删

删 `C:\ProgramData\Microsoft\Windows\Start Menu\Programs` 下的空目录时，`Remove-Item -LiteralPath $p -Force -Recurse` 一律报 `Access to the path ... is denied`，即使 `attrib -r -h -s` 已去掉属性、目录确实为空。

改用 .NET 直接删：

```powershell
[System.IO.Directory]::Delete($p, $true)
```

同机同权限下 7 个空目录一次全过。判断"是否真空"用 `@(Get-ChildItem $p -Recurse -Force -EA SilentlyContinue).Count -eq 0`，别用 `Test-Path`。

教训：**"删不掉"先换 API，再怀疑权限。** 顺手也给 `Remove-Item` 后面那行状态字符串加了保护——脚本里 `Remove-Item ...; "已删"` 这种写法在失败时照样打印"已删"，等于自己骗自己，要让状态输出依赖真实结果（`try/catch` 或 `$?`）。

## robocopy 退出码 8/9 不要回退 .NET

`robocopy /L` 返回 8（有文件被占用）或 9（访问被拒）很常见，但 `Bytes :` 汇总行依然有效。曾写"退出码 ≥8 就改用 .NET 枚举"的回退，结果 `C:\Windows` 那一步从 1 分钟变成 12 分钟。**直接采信汇总行**，或在报告里标注"部分文件不可读"。

顺带一个比退出码更隐蔽的坑：**汇总行的标签是本地化的**。中文 Windows 上打印的是「字节：「文件：」而不是 `Bytes`／`Files`，正则只写英文会让每一行都变成 0，而且不报错、看着像"这个目录真的是空的"。解析一律写成 `'(?:Bytes|字节)'`。

## 目录联接（junction）会把账算两遍

`C:\Documents and Settings` 是 `C:\Users` 的联接点：单独量它 50.07GB / 464,905 文件，跟 `C:\Users` 的 50.07GB / 464,908 几乎一模一样。**两次都算，总量凭空多出 50GB。**

- `robocopy /XJ` 只在**递归过程中**跳过联接；若把一个 junction 路径作为**源根显式传入**，`/XJ` 不生效，照样全量统计。
- 计量前先过滤：`($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0`。
- 典型系统联接：`Documents and Settings`→`Users`、`All Users`→`ProgramData`、`Default User`→`Users\Default`。

实测教训：把 20.8GB 的"账目差额"追了一整轮，最后发现差额本身是假的——一处联接重复计量 + 几处非管理员读数偏低 + pagefile 自己涨了 7GB。

## 父目录被占用时，改用子目录级联接

想给正在运行的软件搬数据目录时，`Rename-Item` 报 `Access to the path ... is denied`，即使该目录能读能写、里面文件能改。原因是进程长期持有该目录句柄（文件监听、工作目录）。

- 先测粒度：试着改一个子目录名，成功就说明可以按子目录搬。
- 退一级：每个可搬的子目录 → 复制 → 校验 → 删原目录 → `mklink /J` 指回。
- 不要试图强删父目录来"腾位置"：删得掉才是灾难，程序下次启动会在空目录里重建，历史数据看着还在联接里、实际已被绕过。
