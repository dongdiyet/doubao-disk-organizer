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
$target = 'D:\06_Videos\.private'
New-Item -ItemType Directory -Path $target -Force | Out-Null
Move-Item -LiteralPath 'D:\06_Videos\<待隐藏目录>' -Destination $target
attrib +h +s $target
```

- 用**点开头的目录名**：即使隐藏属性被关掉，它也排在最前面且不像正常分类。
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
