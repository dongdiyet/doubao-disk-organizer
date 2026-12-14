---
name: disk-organizer
description: 把一块盘（尤其 Windows 数据盘）按用途分类整理到根目录下的英文编号文件夹，并把压缩包与解压后的文件成对放在一起。适用场景：用户说"整理 D 盘""整理磁盘""按类别归到根目录""重装系统后重新整理""压缩包和解压文件放一起""盘里太乱帮我分类""旧版本清理到待删除"。提供只读扫描 → 压缩包配对 → 分批移动 → 日志与一键撤销 → 生成说明文档的完整流程，全程只移动不删除用户数据。
---

# 磁盘分类整理

面向已经装满、结构混乱的数据盘。核心不是"把文件塞进文件夹"，而是先建立一套可复用的**分类骨架 + 配对规则 + 判定标准**，再分批执行，每批留下可撤销的痕迹。

## 四条铁律

1. **只移动，不删除用户数据。** 唯一例外是系统缓存（`Thumbs.db`、`desktop.ini`、`autorun.inf`）和用户明确同意清空的待删除区。
2. **同盘 `Move-Item`，绝不 `Copy-Item`。** 同盘移动只是改目录项，几乎不耗时、不占额外空间、失败无损失。跨盘才谈复制。
3. **压缩包与解压后的文件必须放在同一处。** 这是最高优先级，压倒一切美观考虑。用户翻到一个压缩包时，解压版就在旁边。
4. **每批都要留三件套**：移动记录 CSV、一键撤销脚本、更新后的说明文档。

## 根目录骨架（17 类）

```
01_Installers        安装包（内含 12 个用途子类，见 references/taxonomy.md）
02_Portable_Apps     绿色/便携软件，保持压缩包形态不解压
03_Archives          压缩包专用区（配对中转，通常最后清空但保留壳）
04_Documents         文档、表格、PDF、简历、手册
05_Images            照片、截图、社交图、设计素材、PSD、图包
06_Videos            视频、剧集、录像、运动短片、（隐藏区）
07_Audio             音乐、音效
08_Code_Projects     源码、工程、脚本、SDK、IDE 插件
09_Mobile_Apps       iOS / Android / WP 安装包、UWP 包、固件
10_Phone_Backup      手机整机备份（通常原样不动）
11_Chat_History      微信 / QQ 聊天记录
13_App_Data          软件配置、数据、缓存
14_Browser_Extensions 浏览器扩展、书签
15_Misc              无法归类的零散文件（日志、快捷方式、单文件库）
16_待删除            垃圾暂存区（唯一中文名，内部平铺不分类）
18_3D_CAD           3D 模型、CAD 图纸、工程图
19_AI_Tools          AI 相关安装包、便携程序、模型、应用数据
```

编号即排序，`12`（微软商店包，实际收在 `01_Installers\12_Microsoft_Store`）与 `17`（原待删除，已并入 16）是空号，不必强行补齐。每类的收纳判据与子结构见 `references/taxonomy.md`。

## 工作流程

### 第 0 步：只读扫描，先看清盘面

动任何文件之前先摸清现状，不要边扫边搬。

```powershell
# 直接用体检脚本（推荐）
.\scripts\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md

# 已经想好哪些地方不能动，一并传进去，报告里会列出来
.\scripts\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md -Protected protected.txt

# 或者手动看各类别规模
Get-ChildItem -LiteralPath 'D:\' -Directory | ForEach-Object {
    $f = Get-ChildItem -LiteralPath $_.FullName -File -Recurse -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Name  = $_.Name
        Files = @($f).Count
        GB    = [math]::Round((($f | Measure-Object Length -Sum).Sum / 1GB), 1)
    }
} | Sort-Object Name | Format-Table -AutoSize

# 全盘孤立压缩包（不在任何类别目录下的）
Get-ChildItem -LiteralPath 'D:\' -Recurse -Force -Include *.zip,*.7z,*.rar,*.tar,*.gz -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\\d\d_' } |
    Select-Object FullName, @{n='MB';e={[math]::Round($_.Length/1MB,1)}}
```

同时记下：可用空间、不能碰的活跃目录（`Program Files`、`Users`、`$RECYCLE.BIN`、`System Volume Information`、`Config.Msi`、浏览器与 IM 的数据目录）。

**扫描结果必须落盘再读。** 含中文、emoji 的长清单直接打到控制台容易失败，用 `Out-File` 写到工作目录再 `Read`。

### 第 1 步：分轮次，不要一次做完

20 万文件不可能一轮搞定。骨架期固定四步，精修期按类别切轮：

| 阶段 | 轮次 | 目标 |
|---|---|---|
| 骨架期 | 1 | 按扩展名粗分到顶层类别 |
| 骨架期 | 2 | 压缩包 ↔ 解压件配对，归入 `03_Archives` 中转区 |
| 骨架期 | 3 | 同一程序的所有版本归并成一个"程序族"文件夹 |
| 骨架期 | 4 | 配对区按真实内容分发回各类别，清空中转区 |
| 精修期 | 5+ | **一个类别一轮**：相册一轮、视频一轮、AI 工具一轮…… |
| 末轮 | — | 全盘复查：遗漏、错位、规则冲突 |

精修期不要"一轮把相册和视频都弄完"。一批几千条里出了错，日志会大到没法查；一类一轮，出问题最多损失一类。

每轮结束交付三件套，用户确认后再进下一轮。

### 第 2 步：写计划文件，而不是直接敲移动命令

把一批移动先写成一个 TSV（无表头，三列），人可核对，脚本可执行：

```
环节<TAB>源路径<TAB>目标路径
```

`Sort-Files.ps1` 的约定：目标若指向**已存在的目录**，就落到该目录下沿用原文件名；若指向**不存在的路径**，就当作完整目标路径（借此改名）。重名自动加 ` (2)`、` (3)`，并如实记进日志。

### 第 3 步：预检 → 落地，两步走

`Sort-Files.ps1` 一启动先做**只读预检**，把整批的成色算清楚再动手：

```powershell
# 1. 试算：全量预检 + 逐条演算，不改磁盘、不写日志
.\scripts\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Protected protected.txt -WhatIf

# 2. 落地
.\scripts\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Protected protected.txt

# 3. 有问题就不许动：任何缺源/缺目录/自嵌套都中止
.\scripts\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Strict
```

预检会打印一行汇总，例如 `计划 200 条  OK 178  SAME 2  PROTECTED 3  MISSING 12  NO_DESTDIR 5`，并列出前 20 条问题路径。**一批里若有 12 条缺源，说明路径写错了，先修计划再执行**——不要边跑边跳过，那 12 行警告会被 178 行 OK 淹掉。

结果码：

| 码 | 含义 | 处置 |
|---|---|---|
| `OK` | 已移动 | — |
| `SAME` | 源父目录 == 目标目录且同名 | 原地不动，正常 |
| `PROTECTED` | 命中保护清单 | **拒绝移动**，改计划或确认要动就从清单里删 |
| `MISSING` | 源不存在 | 路径写错或上批已移走，核对 |
| `NO_DESTDIR` | 目标父目录不存在 | 不自动创建（防满盘空壳），先建目录或改路径 |
| `INTO_SELF` | 目标在源目录内部 | 会无限嵌套，改目标 |
| `BADPLAN` | `To` 只有根路径，解析不出文件名 | 补全路径 |

`-WhatIf` 只看不写：不动文件、不建日志，输出里每条的 `[试算]` 目标路径与真落地时一致（重名序号也一致）。

### 第 4 步：生成记录与撤销脚本

```powershell
.\scripts\New-UndoScript.ps1 -Log moves.tsv -OutDir D:\ -Round 1 -Title 'D盘整理'
```

产出 `D盘整理_第1轮_记录.csv` 与 `D盘整理_第1轮撤销还原.ps1`。撤销脚本按**逆序**搬回，自动重建被清空的父目录，因此能连改名、` (2)` 后缀一起还原。生成后必须校验语法错误为 0：

```powershell
$errs = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($ps1, [ref]$null, [ref]$errs)
@($errs).Count   # 必须是 0
```

### 第 5 步：写一份会被人读的说明文档

`XX盘分类说明.md`，至少包含：根目录各类别表（文件数/体积）、重点类别的内部结构树、判定规则、每轮做了什么、回滚顺序、保留原地不动的东西。这份文档的价值在于半年后没人记得某个文件为什么在那个位置。

### 第 6 步：复查

全部轮次结束后再扫一遍：类别目录里是否还有该出去的、根目录是否还有散落文件、空壳目录是否要清、待删除区是否需要清空（**只清内容，保留文件夹**）。

## 压缩包配对（核心算法）

配对是本技能最费劲也最有价值的部分，完整规则见 `references/pairing.md`，骨架如下：

1. 对每个压缩包名做**族键归一化**：去压缩包扩展名 → 去 `[..]`／`【..】`／`(..)` 括号内容 → 去版本号 → 去裸数字 → 去平台修饰词（`x64`、`win`、`portable`、`Setup`、`Green` 等）→ 剩余词小写拼接。
2. 同族键的压缩包、解压目录、可执行文件归入同一个文件夹，**文件夹名用压缩包主名**。
3. 一个族里有多个版本时全部放一起，不预先删旧的。
4. 配对区里若某个包的真实内容是别的东西（zip 里其实是 exe 安装程序、xapk、appxbundle），按**真实内容**归位，别被扩展名骗。
5. 用户明确说"不解压"的（课件、图纸类），保持压缩包，不展开。

## 判定规则速查

| 场景 | 判据 |
|---|---|
| 两个文件是不是重复 | 大小 + SHA256 都一致才算。同名不同分辨率、同名不同格式（`.dng`/`.jpg`）是同一张的多份产物，**都留** |
| 旧版安装包留不留 | 工具类软件：确认新版安装包完整可用 → 旧的进 `16_待删除`。**刻意留档的旧版**（如 iOS 旧版 ipa）不动 |
| 32/64 位并存 | 保留 64 位，32 位进 `16_待删除` |
| 照片什么设备拍的 | 先看 EXIF；没有 EXIF 时看文件名前缀：`WP_` = WindowsPhone，`IMG_YYYYMMDD_HHMMSS` = iPhone，`Screenshot_` = Android，`wp_ss_` = WP 截图，`WIN_` = Windows 相机。字节数与命名格式的巧合比单个前缀更可信 |
| 相机胶卷里的视频 | **留在相册原位**，不抽到视频类 |
| 360 相机素材 | 整个目录不动。工程文件按绝对路径引用素材，一挪全断（写进 `protected.txt`） |

完整判据与边界情况见 `references/judgement.md`。

## 隐藏敏感内容

用户要求"藏起来"时：建以点开头的目录（如 `.private`），移入内容，再打隐藏+系统属性：

```powershell
attrib +h +s "D:\06_Videos\.private"
```

资源管理器默认视图即不可见，地址栏直接输入路径仍可进入。还原用 `attrib -h -s`，撤销脚本里要带上这一句。

## 硬性禁止

前三条由 `Sort-Files.ps1` **硬拦截**（内置保护清单，命中即记 `PROTECTED` 拒不动手），不是靠人记；后三条靠判断。

- 不碰系统目录与根目录系统文件：`Windows`、`Program Files`、`ProgramData`、`Users`、`$RECYCLE.BIN`、`System Volume Information`、`Config.Msi`、`pagefile.sys`、`bootmgr` 等——内置清单已覆盖任何盘根下的这些项，无需配置。
- 用户指定的"绝对不能动"目录（相机工程目录、课件、整机备份）：写进 `protected.txt`，一行一个路径前缀，用 `-Protected` 传入。**不要只写在回复里，要落进文件**——下一批执行时没人记得。
- 不移动目标位于源目录内部的目录（脚本记 `INTO_SELF` 拦下）。
- 不动正在运行的软件的活跃数据目录（浏览器配置、IM 数据库、游戏安装目录）。
- 不跨盘"移动"大目录——那会退化成复制+删除，耗时且中途失败风险高。
- 不为"整齐"给用户的文件乱改名，除非目标位置已有同名且内容不同。
- `16_待删除` 清空时**只删里面的东西，不删文件夹本身**。

## 脚本

| 文件 | 用途 |
|---|---|
| `scripts/scan.ps1` | 只读体检，输出 Markdown 报告（先跑这个）。`-Protected` 会列出本次不动的路径 |
| `scripts/Sort-Files.ps1` | 预检 → 落地。`-Protected` 传保护清单，`-Strict` 有问题即中止，`-WhatIf` 只演算 |
| `scripts/New-UndoScript.ps1` | 日志 → 记录 CSV + 撤销脚本，并自检语法 |
| `scripts/protected.sample.txt` | 保护清单样例，复制成 `protected.txt` 后填自己的路径 |

三者都是纯 PowerShell 7、无外部依赖。参数写法与输出格式见 `references/pitfalls.md` 末尾速查。

## 交付

每轮的 CSV、撤销脚本、说明文档用 `present_files` 一次交付。回复里只讲**结论和需要用户决策的点**，不复述文件清单——用户看得见表格。
