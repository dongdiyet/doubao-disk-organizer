# 判定规则

## 一、重复文件：先分桶再算哈希

全盘 20 万文件逐个算 SHA256 要几个小时。正确做法是**按大小分桶**——大小不同必然不重复，只有同大小才值得算哈希。

```powershell
$all = Get-ChildItem -LiteralPath 'D:\' -File -Recurse -Force -ErrorAction SilentlyContinue |
       Select-Object FullName, Length

# 只保留"至少有另一个文件同样大小"的
$buckets = $all | Group-Object Length | Where-Object { $_.Count -gt 1 }

$dups = foreach ($b in $buckets) {
    $b.Group | ForEach-Object {
        $_ | Add-Member -NotePropertyName Hash -NotePropertyValue (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash -PassThru
    } | Group-Object Hash | Where-Object { $_.Count -gt 1 }
}
```

结果每组内部：保留一份（优先保留在最终分类位置的那份），其余进 `16_待删除`。

**判断"唯一副本"**：待删除区里的文件，拿它的哈希去全盘比对，一个相同哈希都没有 → 它是盘上唯一一份，**不能删**，要先问用户。

## 二、什么不算重复

这几类长得像重复，其实是同一内容的不同产物，**都要保留**：

- 同名不同分辨率：`xxx_Pro.jpg` 与 `xxx_Pro__highres.jpg`
- 同名不同格式：`IMG_1234.dng` 与 `IMG_1234.jpg`、`.nar` 与 `.jpg`
- 同名不同码率：`片子.mkv`（355 MB）与 `片子.mp4`（66 MB）
- 同名但内容不同：两个 `捕获.PNG`，字节数与哈希都不一样，是两次不同的截图

只有 **大小 + SHA256 都一致** 才判重复。

反过来有一条**不属于"都留"**：同一个软件在两个盘各有一份安装目录（`C:\图吧工具箱` 与 `D:\Program Files\图吧工具箱`）。这不叫两个产物，叫装了两遍，见第九节。

## 三、旧版清理

清理旧版只有一个前提：**新版完整可用**。

| 软件类型 | 处理 |
|---|---|
| 工具类（下载器、卸载器、侧载工具、加速器） | 旧版进 `16_待删除`，改名加 `_旧版_` 标识 |
| 便携软件（只有一个压缩包的） | 新旧压缩包都留在一个程序族文件夹里，不删 |
| 手机安装包（`.ipa`／`.apk`） | 用户明确说"这是特意留的旧版"就不动；否则旧版进待删除 |
| 32/64 位并存 | 留 64 位，32 位进待删除 |

判断"哪个是新版"不能只看文件名里的数字——先看文件修改时间，再看版本号语义（`2.0.0.0` 与 `2.0最新版` 可能根本是同一个文件）。

## 四、证书与应用包配对

`.cer`／`.pfx`／`.p12` 不要单独建一个证书类，**跟着它签发的应用包走**：

- `Foo.appxbundle` + `Foo.cer` → 同一个文件夹，放 `09_Mobile_Apps\WindowsPhone`
- `.appinstaller` + 它信任的 `.cer` → 同上
- 实在无法判断归属的证书 → `16_Certificates` 临时放，最终要拆解归位

判断依据按可信度排序：用户记忆 > 同一下载时间的邻近文件 > 文件名相似度。

## 五、照片归属设备

靠文件名前缀判断，不要看 EXIF（慢且常缺失）：

| 前缀／格式 | 设备 |
|---|---|
| `WP_YYYYMMDD_HHMMSS_xxx.jpg` | WindowsPhone 拍摄 |
| `wp_ss_*.png` | WindowsPhone 截图（注意：常在 `Pictures\Screenshots`，不在 Camera Roll） |
| `WIN_YYYYMMDD_*.jpg` | Windows 相机 |
| `IMG_YYYYMMDD_HHMMSS.jpg/heic` | iPhone |
| `Screenshot_YYYYMMDD-*.png` | Android |
| `mmexport*.jpg` | 微信导出 |
| `PANO_*` | 全景 |

**边界情况**：一张 `IMG_20231012_183000_007.dng` 从文件名看像手机拍的，但字节数与运动相机目录里那批 RAW 完全一致、命名格式也一致（`IMG_日期_时间_三位序号`），实际是那台相机拍的。**尺寸+命名格式的巧合，比前缀更可信。**

## 六、必须保留原地的目录

这些目录一动就出事，整理时直接跳过：

```
Program Files / Program Files (x86) / Programs     已安装软件
Users                                              用户配置
Windows / ProgramData                              系统
$RECYCLE.BIN / System Volume Information           回收站与卷信息
Config.Msi                                         安装事务
System Volume Information                          索引
Downloads / Pictures                               系统默认下载与图片库
<任何正在运行软件的活跃数据目录>
```

以及项目型目录：360 相机的 `insta360\Studio\Project`（工程按绝对路径引用素材）、IDE 工作区、游戏安装目录。

## 七、隐藏敏感内容

用户说"藏起来"时的标准做法：

```powershell
$target = 'D:\06_Videos\.隐藏'
New-Item -ItemType Directory -Path $target -Force | Out-Null
Move-Item -LiteralPath 'D:\06_Videos\<待隐藏目录>' -Destination $target
attrib +h +s $target
```

- 目录名用中文点号形式（`.隐藏`），不用 `.private`：中文名对本机用户更可读，点开头保留"排最前且不像正常分类"的性质。改名之前先 `Test-Path` 确认目标名没被占用——本机就出现过 0 字节的 `.private.txt` 占坑，直接改名会报错。
- 加 **Hidden + System** 双属性：资源管理器默认视图彻底不显示。
- 不要改名成看不出内容的随机串——用户自己以后也找不到。
- 在说明文档里写清楚"这里有什么、怎么查看、怎么取消隐藏"，但**不要在聊天回复里写出具体内容名**。

## 八、清空待删除区的流程

1. 列出区内全部文件，逐个算 SHA256。
2. 与全盘比对，标记出"有副本"与"唯一副本"。
3. 唯一副本单独列给用户确认。
4. 用户同意后 `Remove-Item` 清空**内容**，保留目录本身：

```powershell
Get-ChildItem -LiteralPath 'D:\16_待删除' -Force | Remove-Item -Recurse -Force
# 目录本身不要删
```

5. 记下释放的空间量。

## 九、同一程序的多份安装（跨盘重复）

**这是最容易漏的一类浪费。** 典形形态：`C:\图吧工具箱` 与 `D:\Program Files\图吧工具箱` 各 541 MB，文件数、体积完全一致——但在"顶层目录体积排名"里它们只是两个普通目录，名字还不同，按"哪个目录大"的思路永远看不出来。

为什么会发生：安装时选错路径、忘了第一次装在哪、重装系统后旧目录残留、从别的机器整盘拷过来。两份都占空间，只有一份在用。

**只扫一个盘发现不了**，所以 `scan.ps1` 必须带 `-AlsoScan`：

```powershell
.\scripts\scan.ps1 -Root C:\ -AlsoScan D:\ -OutFile C盘体检.md
```

### 留哪一份：按证据强度查

**不要凭"在 Program Files 里就是正版"猜**——本机实例里恰恰是 `D:\Program Files\图吧工具箱` 那份多余。

| 顺序 | 证据 | 怎么查 |
|---|---|---|
| 1 | 卸载表 | `HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*`、`...\WOW6432Node\...\Uninstall\*`、`HKCU:\...\Uninstall\*`，找 `DisplayName` 匹配项，看 `InstallLocation` / `UninstallString` |
| 2 | 快捷方式 | 桌面与 `开始菜单\Programs` 下的 `.lnk`，取 `(New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath` |
| 3 | 目录内自述 | `unins000.dat`、`Config.ini`、日志里的绝对路径 |
| 4 | 修改时间 | 还在用的那份更新 |

两个方向都会错，都要实查：

- **目录里有 `unins000.exe` 不等于注册表里有卸载项。** Inno Setup 装的程序完全可能查不到卸载记录（手动清过注册表、安装时没写、被"免安装化"处理过）。本机 `图吧工具箱` 就是这种情况：有 `unins000.exe`，但 HKLM 81 项 + WOW6432Node 168 项里一条都没有。
- **卸载表查不到也不等于它是绿色版。** 结论只有一句"没有任何记录"，不是"所以是便携版"。

### 判完全重复的条件

文件数一致 + 总体积一致 + 抽样几个同名文件 SHA256 一致 → 判完全重复，留一份。

只满足"体积接近"不够。`C:\Tencent` 与 `D:\Tencent` 体积可能接近，但一份是程序、一份是聊天数据，删了会丢记录。**先比子目录结构**：`Backup`／`Logs`／`Users`／`Cache` 这类数据目录只在一侧出现，就不是重复安装，是"程序 + 数据"。

### 收尾

- 留用的那份**保持原位不动**（在 `Program Files` 里的本来也不该搬）。
- 多余那份进 `16_待删除`，说明文档里记一句"某软件曾装两份，已删 X 盘副本"。
- 两份都确实要用（一台机器两个版本做兼容测试）就都留，并在文档里写明理由。

### 与安装包的关系（易错点）

同一个软件可能同时存在三份东西：正在用的目录、另一盘的重复安装目录、以及 `01_Installers` 里的安装包 `.exe`。**这三者互不替代。**

- 删除重复安装目录时，`01_Installers` 里的安装包要留着（它是重装凭据，与"目录重复"无关）。
- 反过来也不能因为"安装包已经删了"就说目录可以删——判断可删只看有无羏余实例，不看有无安装包。
- 本机实例（被用户当面纠错）：曾断言图吧工具箱"没有安装包"，实际上 `D:\01_Installers\08_System_Utilities\图吧工具箱202601.1安装包.exe` 一直存在。说"没有 X"之前必须先 `Get-ChildItem -Recurse -Filter` 实测，不能从目录里没看到就推定不存在。

## 十、零字节与残缺文件

搬移/复制中断会留下 0 字节的空壳，文件名、扩展名都正常，按体积排名永远看不到它。

判定：

- `Length -eq 0` 且扩展名属于大文件类型（`.iso`／`.vhd`／`.wim`／`.zip`／`.7z`／`.exe`／`.msi`／`.mp4`／`.psd`）→ 疑似残缺。
- `Length -eq 0` 且同族（族键相同）另有非零文件 → 几乎确定残缺。本机实例：`vs2013.5_pro_chs.iso` 0 字节，同族 `vs2015.3.pro_chs.iso` 7.21 GB 完好。
- 正常的 0 字节文件：`Thumbs.db`、`.lock`、空日志、`desktop.ini` 占位。这些不动。

处置：**零字节不等于可以删。** 先找别处有没有完好副本；没有，就是唯一副本已损坏——进 `16_待删除`，并明确告诉用户"这份内容已经没了"，别让他以为是整理时弄丢的。

## 十一、压缩包里装的是软件还是插件

`02_Portable_Apps` 允许"只有压缩包、从未解压"，所以光看目录里有 `.zip` 就归进便携区会出错。**必须开包看条目。**

判定顺序：

1. 列条目：`.zip` 用 `[System.IO.Compression.ZipFile]::OpenRead()`，`.7z`/`.rar` 用 `7z l`。
2. 数 `exe`/`com`/`bat`/`cmd` 与 `dll`/`ocx`。
3. `exe ≥ 1` → 便携软件，留在 `02_Portable_Apps`（保持压缩包形态）。
4. `exe = 0` 且 `dll ≥ 1` → **插件或依赖**，不是软件。归到宿主程序旁。
5. `exe = 0` 且只有图片/字体/配置 → 资源包，按内容进 `05_Images`、`15_Misc` 等。

本机实例（可直接当判例）：

| 包 | 条目 | exe | dll | 结论 |
|---|---|---|---|---|
| `Weather_V1.03_x64.zip` | 1 | 0 | 1 | TrafficMonitor 的天气插件，不是软件 → 并入 `TrafficMonitor_V1.86_x64\` |
| `HardwareMonitor_V1.00_x64.zip` | 4 | 0 | 3 | 同类硬件监控插件，本来就放在 TrafficMonitor 目录里 —— 这是"插件放宿主旁"的现成范例 |
| `TotalUninstaller.zip` | 20 | 1 | 4 | 便携软件，留在 02 |

同目录里"既有插件又有软件"时，以**宿主**为归位依据，不以体积或名字里的版本号为准。

## 十二、PE 盘与"工具集"里夹带的推广件

WinPE 制作的盘、绿色工具合集常被二次打包，塞进 `Udload`、`Soft`、`Promote` 之类子目录，里面是 360/2345/腾讯全家桶安装包，体积往往占整个目录的九成。

判据：

- 子目录名像下载载荷（`Udload`、`Download`、`Soft`），里面是 `360safe+*.exe`、`360sd_*.exe`、`360se+*.exe`、`*zip_yqlm_*.exe`、`MarketSetup_*.exe` 这类改名安装包。
- 文件名里的数字串（`243988`、`n451d131e9c`）是推广渠道号。

处置：工具本体（`BOOT`/`EFI`/`WEPE`/`PELOAD` 等引导文件）留在工具类目录；推广件整目录进 `16_待删除`，并在文档里注明"某工具集夹带 N 个推广安装包，已隔离"。

本机实例：`D:\02_Portable_Apps\hyupzxt\Udload` 里 5 个 360 安装包合计 312MB，占该目录 0.31GB 的绝大部分；已移入 `D:\16_待删除\hyupzxt_Udload_360推广包`。

## 十三、桌面与开始菜单的失效快捷方式

详见 `SKILL.md` 第 7 步与 `scripts\links.ps1`。此处只记判定要点：

- 判"软件是否在用"看卸载表 `InstallLocation` 与可执行文件，**不看快捷方式是否存在**。
- 快捷方式目标消失有两种成因：程序被卸载（`UNINSTALLER` 也一起没了），或目录被搬到别的盘（`REPAIR`，同名文件还能找到）。
- `computer.lnk`、`Control Panel.lnk`、`Run.lnk`、`File Explorer.lnk` 没有文件系统目标，属 shell 命名空间，永远不是死链。
