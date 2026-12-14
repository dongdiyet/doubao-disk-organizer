# 压缩包配对

目标：让"压缩包"和"从它解压出来的东西"永远待在同一个文件夹里。这是整个整理工作里收益最高、也最容易做错的一步。

## 一、为什么不能用哈希表建索引

PowerShell 里用 `@{}` 或 `List` 做索引再查配对，对十万级文件名会出现**命中恒为 0** 的静默失败（键比较行为与预期不符，且不报错）。可靠写法只有一种：

```powershell
# 全量装进数组，线性遍历比较
$records = @(Get-ChildItem -LiteralPath $root -Force)
foreach ($r in $records) {
    foreach ($c in $records) {
        if ($r -eq $c) { continue }
        if ((Get-ClanKey $r.Name) -eq (Get-ClanKey $c.Name)) { ... }
    }
}
```

一万条以内可以接受；超过就先按首字母分桶（用 `StartsWith` 分到 26 个数组），桶内再线性比。

## 二、族键归一化

同一个程序的压缩包、解压目录、exe，名字往往差在这些地方：版本号、平台位宽、`_Green`／`_Portable` 后缀、方括号里的站点名前缀、多余空格、全角括号。全部抹掉后剩下的词，就是"族键"。

```powershell
function Get-ClanKey {
    param([string]$Name)
    $s = $Name

    # 1. 去压缩包扩展名（含分卷）
    $s = $s -replace '(?i)\.(zip|7z|rar|tar|gz|bz2|xz|iso|cab)$', ''
    $s = $s -replace '(?i)\.part\d+$', ''

    # 2. 去各类括号及其内容（半角/全角/方括号）
    $s = $s -replace '[\[【（(][^\]】）)]*[\]】）)]', ''

    # 3. 去版本号：v1.2 / 1.2.3 / v3
    $s = $s -replace '(?i)\bv?\d+(\.\d+)+', ''

    # 4. 去裸数字。注意前瞻：不能吃掉 x64 / x86 里的数字
    $s = $s -replace '(?<![a-z0-9])\d+', ''

    # 5. 去平台与发布修饰词
    $s = $s -replace '(?i)\b(x64|x86|win32|win64|windows|win|portable|green|setup|installer|full|mini|lite|beta|alpha|release|repack|cn|zh|chs|chs|en)\b', ''

    # 6. 去分隔符、压空白、小写
    $s = $s -replace '[ _\-\s\.\+]', ''
    return $s.ToLower()
}
```

**第 4 步的正则是关键。** 写成 `(?<![a-z])\d+` 会把 `x64` 里的 `64` 删掉，让 `Foo_x64` 和 `Foo_x86` 变成同一个键，把 32 位和 64 位误判成同一物。必须用 `(?<![a-z0-9])`。

**不要用 `[System.IO.Path]::GetFileNameWithoutExtension` 去扩展名。** 它对 `Foo.v1.2` 会返回 `Foo.v1`，把版本号当扩展名吃掉。只在后缀属于已知压缩格式时才剥。

## 三、配对判定

| 情况 | 处理 |
|---|---|
| 族键完全相等 | 强匹配，直接归入同一文件夹 |
| 族键互相包含，长度差 ≥ 3 | 弱匹配，列出来人工确认后再动 |
| 族键相等但一个是目录一个是压缩包 | 典型配对，压缩包 + 解压目录同处 |
| 族键相等、多个版本压缩包 | 全部收进同一个程序族文件夹 |

**文件夹名取压缩包主名**（去掉扩展名的原名），不要用族键——族键抹掉了版本号，不可读。

**空格陷阱**：同名程序的两个版本，目录名可能是一个空格、文件名是两个空格（`Steam _v3.3.0` vs `Steam  _v3.1.0`），归一化后仍然是同一族，但人眼看上去是两回事。所以配对结果要**列出来给人看**，不能只报数字。

## 四、别被扩展名骗：看真实内容

压缩包的名字和内容经常不一致。判断真实类型的办法是读文件头：

```powershell
function Get-RealType {
    param([string]$Path)
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $buf = New-Object byte[] 8
        [void]$fs.Read($buf, 0, 8)
    } finally { $fs.Close() }
    $head = [System.Text.Encoding]::ASCII.GetString($buf)

    if ($head.StartsWith('MZ'))                { return 'exe' }
    if ($head.StartsWith('PK'))                { return 'zip-family' }   # zip / appx / xapk / docx
    if ($head.StartsWith('Rar!'))              { return 'rar' }
    if ($buf[0] -eq 0x37 -and $buf[1] -eq 0x7A) { return '7z' }
    if ($head.StartsWith('%PDF'))              { return 'pdf' }
    if ($head.StartsWith('d8'))                { return 'dll' }
    return 'unknown'
}

# zip 家族再细分：解开看有没有特征文件
#   AppxManifest.xml + AppxBlockMap.xml  -> appx / appxbundle / msix
#   AndroidManifest.xml                  -> apk / xapk
#   [Content_Types].xml                  -> docx / xlsx / pptx
```

实战里遇到过三种：名叫 `xxx.zip` 的实际是 `AppxBundle`；名叫 `yyy.zip` 的里面只有一个 exe 安装程序；还有三个名字完全不像的文件——一个是纯版本号字符串、一个带"最新版"字样、一个是普通 exe 名——其实是同一个文件的副本。**同名或同哈希的多个副本，只留一份，其余进待删除。**

## 五、中转区工作法

第一轮不要直接往最终位置搬，先集中到一个中转目录（如 `03_Archives\001_压缩包+已解压文件`）：

1. 把所有孤立压缩包及其疑似解压产物搬进中转区，按程序族分好文件夹。
2. 在中转区里逐族确认：这到底是什么东西、该去哪个类别。
3. 整族搬到最终位置，中转区清空。

这样做的理由：配对判断需要把候选放在一起看，散落在全盘时人无法评估。中转区清空后目录壳保留，下次重装还能直接用。

## 六、分发时的常见判断

| 中转区里的东西 | 去向 |
|---|---|
| 游戏补丁、汉化补丁 | 跟随对应游戏，没有游戏本体就留在便携软件或 `08_Code_Projects` |
| PSD 模板包 | `05_Images\PSD_Templates` |
| PPT／课件压缩包 | `04_Documents`，**用户说不解压就不解压** |
| 3D 模型、CAD | `18_3D_CAD` |
| 剧集、动画 | `06_Videos\<剧名>` |
| Appx／appxbundle | `09_Mobile_Apps\WindowsPhone` 或 `12_Microsoft_Store` |
| 其实是 exe 安装包的"压缩包" | `01_Installers` 对应子类 |
| 手机厂商刷机包、ipcc 配置 | `09_Mobile_Apps` |
