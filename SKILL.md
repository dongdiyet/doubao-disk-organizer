---
name: disk-organizer
description: 把一块盘（尤其 Windows 数据盘）按用途分类整理到根目录下的英文编号文件夹，并把压缩包与解压后的文件成对放在一起。适用场景：用户说"整理 D 盘""整理磁盘""按类别归到根目录""重装系统后重新整理""压缩包和解压文件放一起""盘里太乱帮我分类""旧版本清理到待删除""看看 C 盘有什么能搬到 D 盘""某个软件是不是装了两份""这个文件怎么变成 0 字节了"。提供只读扫描（含跨盘重复安装与残缺文件检查）→ 压缩包配对 → 分批移动 → 日志与一键撤销 → 生成说明文档的完整流程，全程只移动不删除用户数据。
---

# 磁盘分类整理

面向已经装满、结构混乱的数据盘。核心不是"把文件塞进文件夹"，而是先建立一套可复用的**分类骨架 + 配对规则 + 判定标准**，再分批执行，每批留下可撤销的痕迹。

## 五条铁律

1. **只移动，不删除用户数据。** 唯一例外是系统缓存（`Thumbs.db`、`desktop.ini`、`autorun.inf`）和用户明确同意清空的待删除区。
   **"删除/清除"= 先搬进待删除区，不直接抹掉。** 两个暂存区，按盘分工：
   - **数据盘（D:）→ `D:\16_待删除\`**，平铺不分类。
   - **系统盘（C:）→ `C:\Users\<用户>\Desktop\待删除\`**，放桌面上，用户一眼能看到自己删了什么、顺手能翻回来。

   用户说"这个删了"就搬到对应暂存区，处置权留在用户手里；只有在用户明确说"清空待删除"时才真删。
2. **同盘 `Move-Item`，绝不 `Copy-Item`。** 同盘移动只是改目录项，几乎不耗时、不占额外空间、失败无损失。跨盘才谈复制。
3. **压缩包与解压后的文件必须放在同一处。** 这是最高优先级，压倒一切美观考虑。用户翻到一个压缩包时，解压版就在旁边。
4. **每批都要留三件套**：移动记录 CSV、一键撤销脚本、更新后的说明文档。
5. **同一程序只留一份。** 同一个软件在两个盘各装一份（`C:\Foo` 与 `D:\Program Files\Foo`）是纯浪费，而且按顶层目录体积排名根本看不出来——必须用 `-AlsoScan` 跨盘比对，再按证据定哪份在用。见 `references/judgement.md` 第九节。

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

`16_待删除` 只管 D 盘。**C 盘清理另有一个可见的暂存区：`C:\Users\<用户>\Desktop\待删除\`**——放桌面上，用户随时能看见自己删了什么、随手捞回来。两个区都不分类、都平铺、都只在用户明确说"清空"时才真删。

## 工作流程

### 第 0 步：只读扫描，先看清盘面

动任何文件之前先摸清现状，不要边扫边搬。

```powershell
# 直接用体检脚本（推荐）
.\scripts\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md

# 已经想好哪些地方不能动，一并传进去，报告里会列出来
.\scripts\scan.ps1 -Root D:\ -OutFile D:\磁盘体检.md -Protected protected.txt

# 关键：把其它盘也拉进来比，才能发现"同一软件装了两份"
.\scripts\scan.ps1 -Root C:\ -AlsoScan D:\ -OutFile C盘体检.md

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

#### 扫描速度：实测数据与四条策略

同一块盘（SATA SSD，冷缓存）实测，单位是"数完一棵目录树"的墙钟时间：

| 方法 | 样本 | 耗时 | 吞吐 |
|---|---|---|---|
| `robocopy /L /S /XJ /BYTES /NFL /NDL` | 14,192 文件 / 2.54GB | **6.56s** | ≈2,160 文件/秒 |
| `.NET EnumerateFiles` + `FileInfo.Length` | 同上 | 10.44s | ≈1,360 文件/秒 |
| 多目录并行 `ForEach-Object -Parallel -ThrottleLimit 8`（每线程一个 robocopy） | 47 个目录 | 6.2s | 串行同批 **5.4s → 并行更慢** |
| `Get-ChildItem -Recurse -File` | 全 C 盘 47 万文件 | 20 分钟无输出 | 放弃 |
| `Scripting.FileSystemObject` 的 `Folder.Size` | — | 0.06s | **不可用**（只算本层文件，`Library` 返回 0、`AppData\Local\Microsoft` 返回空） |

由此定四条：

1. **用 `robocopy /L` 数体积，不用 `Get-ChildItem -Recurse`。** 快一个数量级，且天然跳过 reparse point（`/XJ`）。解析的是汇总行：`Bytes :` 与 `Files :`。
2. **不要加并行。** 瓶颈在单块盘的元数据 I/O，多线程只是抢同一个队列。实测 47 个目录并行比串行还慢 0.8 秒。
3. **robocopy 退出码 ≥8 就回退 .NET 是毒药。** 曾因为在 `robocopy` 返回 8/9（有文件被占用/访问被拒）时回退到 .NET 枚举，导致 `C:\Windows` 那一步从 1 分钟变成 12 分钟。退出码 8 只代表"部分文件读不到"，`Bytes` 汇总依然有效，直接采信。
4. **一次遍历出多层结果，不要按层重复扫。** 先扫 `C:\Users` 一级、再扫它的二级子目录，等于把 75GB 的树走两遍。正确做法是一个递归遍历在内存里累加 `深度 ≤ 3` 的各级合计，落一次盘。宁可单遍稍慢，也别两遍。

真正的提速来自**减少扫描范围**，不是压榨单次扫描：先只扫决策相关区域（`Users`、下载、桌面、`ProgramData`、非系统盘根目录），`Windows` 与 `Program Files` 只要一级汇总。

扫描报告里有两章是"必看"的，容易跳过但价值最高：

- **跨盘重复安装**：同一软件两个盘各一份。名字往往不同（`C:\图吧工具箱` 与 `D:\Program Files\图吧工具箱`），体积排名看不出来，只能靠 `-AlsoScan` 比对 + 查卸载表/快捷方式定哪份在用。规则见 `references/judgement.md` 第九节。
- **零字节与残缺文件**：搬移中断留下的 0 字节空壳（`vs2013.5_pro_chs.iso` 显示 0 字节，同族另一份却有 7.21 GB）。这类文件按体积排名永远是最后一名。见 `references/judgement.md` 第十节。

### 第 1 步：分轮次，不要一次做完

20 万文件不可能一轮搞定。按依赖顺序切轮：

| 轮次 | 目标 |
|---|---|
| 1 | 按扩展名粗分到顶层类别，建立骨架 |
| 2 | 压缩包 ↔ 解压件配对，归入 `03_Archives` 中转区 |
| 3 | 同一程序的所有版本归并成一个"程序族"文件夹 |
| 4 | 配对区按真实内容分发回各类别，清空中转区 |
| 5+ | 逐类精修（相册按设备拆、子类细分、旧版清理、重复清理） |
| 末轮 | 全盘复查：遗漏、错位、规则冲突 |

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

# 4. 个例放行：已核实是"误放在 Programs 下的绿色软件"，只放开这一条精确路径
.\scripts\Sort-Files.ps1 -Plan plan.tsv -Log moves.tsv -Allow 'D:\Programs\某个绿色工具'
```

预检会打印一行汇总，例如 `计划 200 条  OK 178  SAME 2  PROTECTED 3  MISSING 12  NO_DESTDIR 5`，并列出前 20 条问题路径。**一批里若有 12 条缺源，说明路径写错了，先修计划再执行**——不要边跑边跳过，那 12 行警告会被 178 行 OK 淹掉。

结果码：

| 码 | 含义 | 处置 |
|---|---|---|
| `OK` | 已移动 | — |
| `SAME` | 源父目录 == 目标目录且同名 | 原地不动，正常 |
| `PROTECTED` | 命中保护清单 | **拒绝移动**，改计划或确认要动就从清单里删 |
| `OVERRIDDEN` | 命中保护但被 `-Allow` 放行 | 已移动，日志里留痕，需在说明文档里写明理由 |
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

### 第 7 步：快捷方式体检

搬完软件目录，桌面和开始菜单会留一堆指向老路径的快捷方式——**文件搬走了，快捷方式不会跟着走**。这一步固定放在每轮搬移之后。

```powershell
# 只扫描，出清单（默认不输出全量行，要明细加 -PassThru）
.\scripts\links.ps1 -Roots "$env:USERPROFILE\Desktop","C:\Users\Public\Desktop","$env:APPDATA\Microsoft\Windows\Start Menu","C:\ProgramData\Microsoft\Windows\Start Menu"

# 指定可在其中"找同名文件"的根目录，避免全盘枚举
.\scripts\links.ps1 -SearchRoot 'D:\02_Portable_Apps','D:\Programs','D:\03_Archives' -PassThru | Where-Object State -ne 'OK'

# 落地：能改指的改指，改不了的挪进隔离区
.\scripts\links.ps1 -SearchRoot 'D:\02_Portable_Apps' -Fix -Quarantine 'D:\16_待删除\失效快捷方式'
```

分类含义：

| State | 含义 | 处置 |
|---|---|---|
| `OK` | 目标存在 | 不动 |
| `URL` | `.url` 网络快捷方式 | 不动（在线资源无从校验） |
| `REPAIR` | 目标不在原处，但在 `-SearchRoot` 里找到同名文件 | `-Fix` 改指到新位置 |
| `DEAD` | 目标不存在，搜索范围内也找不到 | 隔离到 `-Quarantine`，确认无用后清空 |
| `UNINSTALLER` | 快捷方式本身指向卸载器，而卸载器已不在 | 隔离（软件已卸，卸载入口是死链） |
| `NO_TARGET` | shell 虚拟项（`computer.lnk`/`Control Panel.lnk`/`Run.lnk`） | 不动，属系统命名空间 |

两条纪律：

- **快捷方式存在 ≠ 软件还装着。** 判断某软件在用，看卸载表 `InstallLocation` 和可执行文件本身，不看桌面有没有图标。
- **不要为了"清爽"批量删桌面图标。** 只处理 `DEAD`/`UNINSTALLER`，且先挪进隔离区而不是永久删除——用户可能正打算重装。

扫描一个典型桌面+开始菜单（约 170 条）实测 9.9 秒。慢的原因是初版在全盘按文件名搜目标，撞上 `D:\Config.Msi` 直接抛异常；现版本只在 `-SearchRoot` 给的范围里按"同名父目录 + 同名文件"有限下探。

### 第 8 步：搬"正在运行的软件"的数据目录（目录联接）

用户说"把这软件的文件搬到 D 盘"时，程序往往正开着——直接跨盘 `Move-Item` 会失败或让程序报错。做法是**搬走实体 + 在原路径留一个 directory junction**，程序完全无感。

```powershell
Set-Location 'C:\'                                        # 关键：当前目录不能在待搬目录里，否则改不了名
$src = 'C:\Users\<用户>\Doubao'; $dst = 'D:\19_AI_Tools\Doubao'
& robocopy $src $dst /E /XJ /R:0 /W:0 /NFL /NDL /NJH /NJS  # 先复制
# 校验文件数 + 字节数两边相等，再往下
Rename-Item -LiteralPath $src -NewName 'Doubao_搬移中'      # 父目录能改名 → 可整体联接
cmd /c "mklink /J `"$src`" `"$dst`""                       # junction 不需要管理员
Remove-Item -LiteralPath 'C:\Users\<用户>\Doubao_搬移中' -Recurse -Force
```

**父目录改名报 `Access denied` 说明它被某个进程长期持有**（文件监听器、CWD）。这时退一级：哪个子目录能改名就搬哪个，逐个 `mklink /J`。实机实例：豆包根目录被进程占着改不了名，但 `chats` 下 10 个日期子目录全部可改，于是做成 10 个 junction，界面与所有历史路径照样可用。

三条纪律：

- **搬完必须探针**：`Test-Path` 一个已知存在的文件（走原路径），不是只看目录在不在。
- **撤销**：删掉 junction（`Remove-Item` 对 junction 只删链接，不动实体），再把 D 上的实体搬回原位。
- **计量**：`robocopy` 显式以 junction 根为源时 `/XJ` 不生效，会把实体重复算一遍（`C:\Documents and Settings` → `C:\Users` 就是这么虚增 50GB 的）。算总量前按 `Attributes -band ReparsePoint` 把联接排除。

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
| 同一软件两个盘各有一份 | **不是"都留"**。先查卸载表 `InstallLocation`、再查快捷方式 `TargetPath`，定哪份在用，另一份进 `16_待删除` |
| 目录里有 `unins000.exe`，算不算安装版 | 算安装版，但**不代表注册表里有卸载项**——必须实查卸载表，不能推断 |
| 压缩包里没有 exe，只有 dll/ocx | **是插件或依赖，不是便携软件。** 归到宿主程序旁（如 `TrafficMonitor` 的 `Weather.dll` 放 `TrafficMonitor_V1.86_x64\`），不进 `02_Portable_Apps` |
| 目录里只有一个压缩包、从未解压 | `02_Portable_Apps` 允许保持压缩包形态；但先开包看内容——`exe 0 个 / dll N 个` 就是插件，`exe ≥1` 才是软件。`.7z`/`.rar` 用 `7z l` 看，`.zip` 用 `ZipFile::OpenRead` 看条目名 |
| 便携目录里混进 360/2345 等全家桶安装包 | 典型是 PE 盘或"工具集"被人二次打包夹带的推广件（如 `hyupzxt\Udload\360safe+*.exe`）。按推广件处理，整目录进 `16_待删除`，不算工具本体 |
| 桌面/开始菜单快捷方式指向不存在 | 用 `scripts\links.ps1` 判：`REPAIR` 改指、`DEAD`/`UNINSTALLER` 隔离到 `16_待删除`。**快捷方式在 ≠ 软件还装着** |
| 这软件有没有安装包 | 去 `01_Installers` 各子类里搜同名安装包，**不要只看安装目录内部**。有安装包就"卸载后重装到目标盘"，比搬目录安全 |
| 大文件 0 字节 | 疑似搬移/下载中断。同族另有非零文件即判残缺；**零字节不等于可删**，先找完好副本 |
| 旧版安装包留不留 | 工具类软件：确认新版安装包完整可用 → 旧的进 `16_待删除`。**刻意留档的旧版**（如 iOS 旧版 ipa）不动 |
| 32/64 位并存 | 保留 64 位，32 位进 `16_待删除` |
| 照片什么设备拍的 | 靠文件名前缀：`WP_` = WindowsPhone，`IMG_YYYYMMDD_HHMMSS` = iPhone，`Screenshot_` = Android，`wp_ss_` = WP 截图，`WIN_` = Windows 相机 |
| 相机胶卷里的视频 | **留在相册原位**，不抽到视频类 |
| 360 相机素材 | 整个目录不动。工程文件按绝对路径引用素材，一挪全断 |

完整判据与边界情况见 `references/judgement.md`。

## 隐藏敏感内容

用户要求"藏起来"时：建以点开头的目录，**名字用中文 `.隐藏`**（不要用 `.private`——实机上原来那个已按用户要求改名），移入内容，再打隐藏+系统属性：

```powershell
New-Item -ItemType Directory -Path 'D:\06_Videos\.隐藏'
Move-Item 'D:\06_Videos\某些视频' 'D:\06_Videos\.隐藏\'
attrib +h +s 'D:\06_Videos\.隐藏'
```

资源管理器默认视图即不可见，地址栏直接输入路径仍可进入。还原用 `attrib -h -s` 再改回原名，撤销脚本里两件都要带上。

改名前先确认目标名没被占用——实机 `D:\06_Videos` 下曾有一个 0 字节的 `.private.txt` 占着旧语义的坑，改名时容易看错。

## 硬性禁止

前三条由 `Sort-Files.ps1` **硬拦截**（内置保护清单，命中即记 `PROTECTED` 拒不动手），不是靠人记；其余靠判断。

- 不碰系统目录与根目录系统文件：`Windows`、`Program Files`、`ProgramData`、`Users`、`$RECYCLE.BIN`、`System Volume Information`、`Config.Msi`、`pagefile.sys`、`bootmgr` 等——内置清单已覆盖任何盘根下的这些项，无需配置。
- 用户指定的"绝对不能动"目录（相机工程目录、课件、整机备份）：写进 `protected.txt`，一行一个路径前缀，用 `-Protected` 传入。**不要只写在回复里，要落进文件**——下一批执行时没人记得。
- 不移动目标位于源目录内部的目录（脚本记 `INTO_SELF` 拦下）。
- 不动正在运行的软件的活跃数据目录（浏览器配置、IM 数据库、游戏安装目录）——要搬就用第 8 步的目录联接法。
- 不跨盘"移动"大目录——那会退化成复制+删除，耗时且中途失败风险高。
- 不为"整齐"给用户的文件乱改名，除非目标位置已有同名且内容不同。
- `16_待删除` 与桌面 `待删除` 清空时**只删里面的东西，不删文件夹本身**。
- **不做没验证的断言。** 不凭目录里有 `unins000.exe` 就说"注册表里有卸载项"，不凭"在 `Program Files` 里"就说"这份在用"，不凭没翻 `01_Installers` 就说"没有安装包"。查过再说，查不到就说查不到。
- 删除系统目录内容（`SoftwareDistribution`、`Windows\Temp`）必须提权，删除后 `Test-Path` 复核；往回收站扔之前先算配额，超配额会变成永久删除。

## 脚本

| 文件 | 用途 |
|---|---|
| `scripts/scan.ps1` | 只读体检，输出 Markdown 报告（先跑这个）。`-Protected` 列出本次不动的路径；`-AlsoScan D:\` 把其它盘拉进来查跨盘重复安装 |
| `scripts/Sort-Files.ps1` | 预检 → 落地。`-Protected` 传保护清单，`-Strict` 有问题即中止，`-WhatIf` 只演算 |
| `scripts/New-UndoScript.ps1` | 日志 → 记录 CSV + 撤销脚本，并自检语法 |
| `scripts/links.ps1` | 快捷方式体检：扫桌面/开始菜单，分 `OK`/`URL`/`REPAIR`/`DEAD`/`UNINSTALLER`/`NO_TARGET`；`-Fix` 改指+隔离，`-SearchRoot` 限定搜索范围，`-PassThru` 输出明细 |
| `scripts/scan-fast.ps1` | 目录体积快扫（每目录一次 `robocopy /L`，边算边写 CSV）。用于"一批目录各占多少"这种横向排名 |
| `scripts/protected.sample.txt` | 保护清单样例，复制成 `protected.txt` 后填自己的路径 |

全部脚本都是纯 PowerShell 7、无外部依赖。参数写法与输出格式见 `references/pitfalls.md` 末尾速查。

## 交付

每轮的 CSV、撤销脚本、说明文档用 `present_files` 一次交付。回复里只讲**结论和需要用户决策的点**，不复述文件清单——用户看得见表格。
