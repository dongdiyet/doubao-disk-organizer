# PowerShell 实操坑与脚本速查

## 一、环境

- Windows 本机通常**禁用 Bash 工具**，一律用 PowerShell 工具（pwsh 7）。
- `$env:TEMP` 不一定在 `AppData\Local\Temp`，要读临时文件先 `Write-Output $env:TEMP` 确认真实路径。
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
含中文、emoji、特殊符号的上千行清单打到控制台容易失败。对策：`Out-File` 写到工作目录，再用 `Read` 读回来。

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

**中文脚本存 UTF-8 BOM**
用 `[System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($true)))` 落盘，避免被 Windows PowerShell 5.1 按 GBK 读成乱码。`Export-Csv` 用 `-Encoding utf8BOM`。

**撤销脚本末尾留 `Read-Host`**
双击运行时可看到结果再关窗，是好事。但自动化测试要喂空输入：`'' | & pwsh -NoProfile -File undo.ps1`。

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
| `-WhatIf` | 试算，不落地（CmdletBinding 自动提供） |

`To` 语义：
- 指向**已存在的目录** → 落到该目录下，沿用源文件名
- 指向**不存在的路径** → 视作完整目标路径，可借此改名
- 重名自动加 ` (2)`、` (3)`

`Result` 取值：`OK` / `MISSING`（源不存在）/ `NO_DESTDIR`（目标父目录不存在）/ `SAME`（原地打转）。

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

## 五、日志格式

```
Tag<TAB>From<TAB>To<TAB>Result
```

`From` 必须是**移动前**的真实路径，`To` 必须是**移动后**的真实路径（含自动加的序号后缀）。撤销脚本正是靠这一对做逆向操作，任何一个字段写错都会导致还原失败。
