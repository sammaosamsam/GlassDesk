# -*- coding: utf-8 -*-
<#
GlassDesk 桌面整理（围栏 v1.0）
- 玻璃围栏：把桌面条目按分类装进可拖拽 / 可缩放的圆角玻璃盒子
- 双击图标打开，图标可在盒子之间拖动归类
- 隐藏系统原生桌面图标，退出时自动恢复
- 配置保存在本目录 fence_layout.json
#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$PACK   = $PSScriptRoot
$ICD    = Join-Path $PACK 'icons'
$LAYOUT = Join-Path $PACK 'fence_layout.json'
$script:ws = New-Object -ComObject WScript.Shell

# ---------- Win32 ----------
$cs = @'
using System;
using System.Runtime.InteropServices;
public class FenceNative {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindow(string cls, string win);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string win);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")]
    public static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")]
    public static extern int SetWindowLong(IntPtr h, int idx, int val);
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern uint ExtractIconEx(string file, int idx, IntPtr[] large, IntPtr[] small, uint n);
    public static IntPtr GetDefView() {
        IntPtr p = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "Progman", null);
        IntPtr d = FindWindowEx(p, IntPtr.Zero, "SHELLDLL_DefView", null);
        if (d != IntPtr.Zero) return d;
        IntPtr w = IntPtr.Zero;
        while ((w = FindWindowEx(IntPtr.Zero, w, "WorkerW", null)) != IntPtr.Zero) {
            d = FindWindowEx(w, IntPtr.Zero, "SHELLDLL_DefView", null);
            if (d != IntPtr.Zero) return d;
        }
        return IntPtr.Zero;
    }
    public static IntPtr ListView() {
        IntPtr d = GetDefView();
        if (d == IntPtr.Zero) return IntPtr.Zero;
        return FindWindowEx(d, IntPtr.Zero, "SysListView32", null);
    }
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr SHGetFileInfo(string path, uint attr, ref SHFILEINFO fi, uint cb, uint flags);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct SHFILEINFO {
        public IntPtr hIcon;
        public int iIcon;
        public uint dwAttributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=260)] public string szDisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=80)] public string szTypeName;
    }
    public static IntPtr GetIcon(string path) {
        IntPtr[] l = new IntPtr[1];
        uint n = ExtractIconEx(path, 0, l, null, 1);
        if (n > 0 && l[0] != IntPtr.Zero) return l[0];
        SHFILEINFO fi = new SHFILEINFO();
        IntPtr r = SHGetFileInfo(path, 0, ref fi, (uint)Marshal.SizeOf(fi), 0x100);
        if (r != IntPtr.Zero && fi.hIcon != IntPtr.Zero) return fi.hIcon;
        return IntPtr.Zero;
    }
}
'@
Add-Type -TypeDefinition $cs
Add-Type -AssemblyName System.Drawing

# ---------- 单实例 ----------
$script:mutex = New-Object System.Threading.Mutex($false, 'Global\GlassDeskFence')
if (-not $script:mutex.WaitOne(0)) { exit }

# ---------- 配置 ----------
function Get-DefaultLayout {
    $sw = [System.Windows.SystemParameters]::PrimaryScreenWidth
    $sh = [System.Windows.SystemParameters]::PrimaryScreenHeight
    $leftW = [int]($sw * 0.28); if ($leftW -lt 460) { $leftW = 460 }
    $col2  = 24 + $leftW + 24
    $col2W = [int]($sw * 0.24)
    if ($col2W -lt 380) { $col2W = 380 }
    return [ordered]@{
        style = 'light'
        boxes = @(
            @{ name = '常用软件';  x = 24;   y = 28;  w = $leftW; h = 442; items = @() },
            @{ name = '系统与网络'; x = $col2; y = 28;  w = $col2W; h = 250; items = @() },
            @{ name = '文档资料';  x = $col2; y = 300; w = $col2W; h = 290; items = @() },
            @{ name = '备份归档';  x = 24;   y = 492; w = $leftW; h = 330; items = @() }
        )
    }
}

function Load-Layout {
    if (Test-Path -LiteralPath $LAYOUT) {
        try {
            $raw = Get-Content -LiteralPath $LAYOUT -Raw -Encoding UTF8
            $obj = $raw | ConvertFrom-Json
            $boxes = @()
            foreach ($b in $obj.boxes) {
                $boxes += @{ name = $b.name; x = [double]$b.x; y = [double]$b.y; w = [double]$b.w; h = [double]$b.h; items = @($b.items) }
            }
            return [ordered]@{ style = $(if ($obj.style) { $obj.style } else { 'light' }); boxes = $boxes }
        } catch { }
    }
    return Get-DefaultLayout
}

function Save-Layout {
    $obj = [ordered]@{ style = $script:layout.style; boxes = @() }
    foreach ($b in $script:layout.boxes) {
        $obj.boxes += [ordered]@{
            name = $b.name; x = [int]$b.x; y = [int]$b.y; w = [int]$b.w; h = [int]$b.h; items = @($b.items)
        }
    }
    $json = $obj | ConvertTo-Json -Depth 6
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($LAYOUT, $json, $utf8)
}

# ---------- 桌面条目 ----------
function Get-DesktopItems {
    $list = New-Object System.Collections.ArrayList
    foreach ($d in @((Join-Path $env:USERPROFILE 'Desktop'), 'C:\Users\Public\Desktop')) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $d -Force)) {
            if ($f.Name -eq 'desktop.ini') { continue }
            if ($f.Attributes -band [System.IO.FileAttributes]::Hidden) { continue }
            $disp = $f.BaseName
            if (-not $f.PSIsContainer -and $f.Extension.ToLower() -ne '.lnk') { $disp = $f.Name }
            [void]$list.Add([pscustomobject]@{
                Path   = $f.FullName
                Name   = $disp
                IsDir  = $f.PSIsContainer
                Ext    = $f.Extension.ToLower()
            })
        }
    }
    return $list
}

function Get-Category($it) {
    $n = $it.Name.ToLower()
    if ($it.IsDir) { return '文档资料' }
    if ($n -like '*控制面板*' -or $n -like '*cmd*' -or $n -like '*regedit*' -or $n -like '*nmap*' -or $n -like '*shell*' -or $n -like '*nat*' -or $n -like '*ftp*' -or $n -like '*路由*') { return '系统与网络' }
    switch ($it.Ext) {
        '.lnk'  { return '常用软件' }
        '.exe'  { return '常用软件' }
        '.url'  { return '常用软件' }
        '.msc'  { return '系统与网络' }
        '.rar'  { return '备份归档' }
        '.zip'  { return '备份归档' }
        '.7z'   { return '备份归档' }
        '.zst'  { return '备份归档' }
        '.iso'  { return '备份归档' }
        '.docx' { return '文档资料' }
        '.xlsx' { return '文档资料' }
        '.pptx' { return '文档资料' }
        '.pdf'  { return '文档资料' }
        '.txt'  { return '文档资料' }
        '.md'   { return '文档资料' }
        '.html' { return '文档资料' }
        '.png'  { return '文档资料' }
        '.svg'  { return '文档资料' }
        default { return '文档资料' }
    }
}

# ---------- 图标 ----------
# 读主题映射表：桌面上散落的 .exe 也能显示成玻璃图标
$script:iconMap = @{}
function Build-IconMap {
    $script:iconMap = @{}
    try {
    $cfgPath = Join-Path $PACK 'install_config.json'
    if (Test-Path -LiteralPath $cfgPath) {
        $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $src = $cfg.icons_light
        if ($script:layout.style -ne 'light') { $src = $cfg.icons }
        if (-not $src) { $src = $cfg.icons }
        foreach ($p in $src.PSObject.Properties) { $script:iconMap[$p.Name.ToLower()] = $p.Value }
    }
    } catch { }
}

function Get-IconImage([string]$path) {
    try {
        if ($path -like '*.lnk') {
            $sc = $script:ws.CreateShortcut($path)
            $loc = ($sc.IconLocation -split ',')[0]
            if ($loc -and (Test-Path -LiteralPath $loc) -and $loc.ToLower().EndsWith('.ico')) {
                $r = New-IcoImage $loc
                Dbg ("ICO ok: " + $path + " -> " + $loc + " " + $r.PixelWidth)
                return $r
            }
            Dbg ("ICO miss: " + $path + " loc=[" + $loc + "]")
            if ($sc.TargetPath -and (Test-Path -LiteralPath $sc.TargetPath)) {
                $im = New-NativeImage $sc.TargetPath
                if ($im) { return $im }
            }
            return $null
        }
        # 散落的 exe：优先用主题映射表里的玻璃图标
        if ($path.ToLower().EndsWith('.exe')) {
            $key = [System.IO.Path]::GetFileName($path).ToLower()
            if ($script:iconMap.ContainsKey($key)) {
                $ico = Join-Path $ICD $script:iconMap[$key]
                if (Test-Path -LiteralPath $ico) { return (New-IcoImage $ico) }
            }
        }
        if ($path.ToLower().EndsWith('.ico')) { return (New-IcoImage $path) }
        return (New-NativeImage $path)
    } catch { Dbg ("ICO err: " + $path + " " + $_.Exception.Message); return $null }
}

function Dbg([string]$m) {
    try { [System.IO.File]::AppendAllText((Join-Path $PACK 'fence_debug.log'), ($m + "`r`n"), [System.Text.Encoding]::UTF8) } catch { }
}

function New-IcoImage([string]$p) {
    $b = New-Object System.Windows.Media.Imaging.BitmapImage
    $b.BeginInit()
    $b.UriSource = New-Object System.Uri($p)
    $b.DecodePixelWidth = 72
    $b.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $b.EndInit()
    $b.Freeze()
    return $b
}

function New-NativeImage([string]$p) {
    $h = [FenceNative]::GetIcon($p)
    if ($h -eq [IntPtr]::Zero) { return $null }
    $src = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
        $h, [System.Windows.Int32Rect]::Empty,
        [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
    $src.Freeze()
    return $src
}

# ---------- 状态 ----------
$script:layout = Load-Layout
Build-IconMap
$script:items  = Get-DesktopItems
$script:boxUi  = @{}

# 把没归类的桌面条目自动分到盒子
function Sync-Items {
    $allPaths = @{}
    foreach ($b in $script:layout.boxes) { foreach ($p in $b.items) { $allPaths[$p] = $true } }
    $names = @{}
    foreach ($b in $script:layout.boxes) { $names[$b.name] = $true }
    $fallback = '常用软件'
    foreach ($it in $script:items) {
        if ($allPaths.ContainsKey($it.Path)) { continue }
        $cat = Get-Category $it
        if (-not $names.ContainsKey($cat)) { $cat = $fallback }
        foreach ($b in $script:layout.boxes) {
            if ($b.name -eq $cat) { $b.items = @($b.items) + $it.Path; break }
        }
    }
    # 清掉已经不存在的条目
    foreach ($b in $script:layout.boxes) {
        $keep = @()
        foreach ($p in $b.items) { if (Test-Path -LiteralPath $p) { $keep += $p } }
        $b.items = $keep
    }
}

Sync-Items

# ---------- 主题 ----------
function Theme {
    if ($script:layout.style -eq 'dark') {
        return @{
            boxBg   = '#CC1C212B'
            boxBg2  = '#CC0E1116'
            border  = '#3DFFFFFF'
            title   = '#EEF2F8'
            sub     = '#8FA0B8'
            tileHov = '#22FFFFFF'
            shadow  = '#66000000'
        }
    }
    return @{
        boxBg   = '#E8E2E9F6'
        boxBg2  = '#DCD2DDEF'
        border  = '#F2FFFFFF'
        title   = '#252D3B'
        sub     = '#5F6B7E'
        tileHov = '#22000000'
        shadow  = '#38566A94'
    }
}

# ---------- 界面 ----------
$sw = [System.Windows.SystemParameters]::PrimaryScreenWidth
$sh = [System.Windows.SystemParameters]::PrimaryScreenHeight

$win = New-Object System.Windows.Window
$win.WindowStyle = 'None'
$win.AllowsTransparency = $true
$win.Background = [System.Windows.Media.Brushes]::Transparent
$win.ShowInTaskbar = $false
$win.WindowStartupLocation = 'Manual'
$win.Left = 0; $win.Top = 0
$win.Width = $sw; $win.Height = $sh
$win.ResizeMode = 'NoResize'
$win.Title = 'GlassDesk 桌面整理'

$canvas = New-Object System.Windows.Controls.Canvas
$canvas.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(1, 0, 0, 0))
$win.Content = $canvas

$script:font = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')

function New-Tile($it) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Width = 88
    $sp.Margin = New-Object System.Windows.Thickness(2, 5, 2, 5)
    $sp.Tag = $it

    $bd = New-Object System.Windows.Controls.Border
    $bd.Width = 84; $bd.Height = 84
    $bd.CornerRadius = New-Object System.Windows.CornerRadius(15)
    $bd.Background = [System.Windows.Media.Brushes]::Transparent

    $img = New-Object System.Windows.Controls.Image
    $img.Width = 62; $img.Height = 62
    $img.Stretch = 'Uniform'
    $src = Get-IconImage $it.Path
    if ($src) { $img.Source = $src }
    $img.HorizontalAlignment = 'Center'
    $img.VerticalAlignment = 'Center'
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, [System.Windows.Media.BitmapScalingMode]::HighQuality)
    $bd.Child = $img
    [void]$sp.Children.Add($bd)

    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $it.Name
    $tb.FontFamily = $script:font
    $tb.FontSize = 11
    $tb.TextAlignment = 'Center'
    $tb.TextWrapping = 'Wrap'
    $tb.MaxHeight = 30
    $tb.Margin = New-Object System.Windows.Thickness(0, 4, 0, 0)
    $tb.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString((Theme).title))
    [void]$sp.Children.Add($tb)

    $isLnk = $it.Path.ToLower().EndsWith('.lnk')
    if ($isLnk) { $sp.ToolTip = $it.Path }

    $sp.Add_MouseEnter({
        param($s, $e)
        $b = $s.Children[0]
        $b.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString((Theme).tileHov))
    })
    $sp.Add_MouseLeave({
        param($s, $e)
        $s.Children[0].Background = [System.Windows.Media.Brushes]::Transparent
    })
    $sp.Add_MouseLeftButtonDown({
        param($s, $e)
        if ($e.ClickCount -eq 2) {
            $item = $s.Tag
            try { Start-Process -FilePath $item.Path } catch { }
        }
    })
    $sp.Add_MouseMove({
        param($s, $e)
        if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
        if (-not $s.IsMouseCaptured) {
            $s.CaptureMouse()
            $script:dragItem = $s.Tag
        }
        $pos = $e.GetPosition($canvas)
        if ($script:dragStart) {
            $dx = [Math]::Abs($pos.X - $script:dragStart.X)
            $dy = [Math]::Abs($pos.Y - $script:dragStart.Y)
            if ($dx -gt 8 -or $dy -gt 8) {
                $s.ReleaseMouseCapture()
                $script:dragStart = $null
                $do = New-Object System.Windows.DataObject
                $do.SetData('GlassDeskItem', $script:dragItem.Path)
                [void][System.Windows.DragDrop]::DoDragDrop($s, $do, [System.Windows.DragDropEffects]::Move)
            }
        } else {
            $script:dragStart = @{ X = $pos.X; Y = $pos.Y }
        }
    })
    $sp.Add_MouseLeftButtonUp({
        param($s, $e)
        if ($s.IsMouseCaptured) { $s.ReleaseMouseCapture() }
        $script:dragStart = $null
    })
    $sp.Add_MouseRightButtonUp({
        param($s, $e)
        $item = $s.Tag
        $cm = New-Object System.Windows.Controls.ContextMenu
        $mi1 = New-Object System.Windows.Controls.MenuItem
        $mi1.Header = '打开'
        $mi1.Add_Click({ Start-Process -FilePath $item.Path })
        [void]$cm.Items.Add($mi1)
        $mi2 = New-Object System.Windows.Controls.MenuItem
        $mi2.Header = '打开所在位置'
        $mi2.Add_Click({
            if ($item.IsDir) { Start-Process explorer.exe $item.Path }
            else { Start-Process explorer.exe ('/select,"' + $item.Path + '"') }
        })
        [void]$cm.Items.Add($mi2)
        $mi3 = New-Object System.Windows.Controls.MenuItem
        $mi3.Header = '移到「其他」'
        $mi3.Add_Click({ Move-ItemToBox $item '其他' })
        [void]$cm.Items.Add($mi3)
        [void]$cm.Items.Add((New-Object System.Windows.Controls.Separator))
        $mi4 = New-Object System.Windows.Controls.MenuItem
        $mi4.Header = '删除文件'
        $mi4.Add_Click({
            $r = [System.Windows.MessageBox]::Show('确定删除「' + $item.Name + '」？（进入回收站）', '删除确认', 'YesNo', 'Question')
            if ($r -eq 'Yes') {
                try {
                    if ($item.IsDir) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($item.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') }
                    else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($item.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') }
                    Refresh-All
                } catch { }
            }
        })
        [void]$cm.Items.Add($mi4)
        $cm.IsOpen = $true
        $e.Handled = $true
    })
    return $sp
}

function Move-ItemToBox($item, [string]$boxName) {
    foreach ($b in $script:layout.boxes) {
        $b.items = @($b.items | Where-Object { $_ -ne $item.Path })
    }
    $hit = $false
    foreach ($b in $script:layout.boxes) {
        if ($b.name -eq $boxName) { $b.items = @($b.items) + $item.Path; $hit = $true; break }
    }
    if (-not $hit) {
        $nb = @{ name = $boxName; x = 700; y = 520; w = 380; h = 240; items = @($item.Path) }
        $script:layout.boxes = @($script:layout.boxes) + $nb
        [void](New-BoxUi $nb)
    }
    Save-Layout
    Refresh-All
}

function Rebuild-Box($box) {
    $u = $script:boxUi[$box.name]
    if (-not $u) { return }
    $u.Panel.Children.Clear()
    $n = 0
    foreach ($p in $box.items) {
        $it = $script:items | Where-Object { $_.Path -eq $p } | Select-Object -First 1
        if (-not $it) { continue }
        [void]$u.Panel.Children.Add((New-Tile $it))
        $n++
    }
    $u.Count.Text = "$n 项"
    if ($n -eq 0) {
        $tip = New-Object System.Windows.Controls.TextBlock
        $tip.Text = '（把图标拖到这里）'
        $tip.FontFamily = $script:font
        $tip.FontSize = 11
        $tip.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString((Theme).sub))
        $tip.Margin = New-Object System.Windows.Thickness(10, 8, 0, 0)
        [void]$u.Panel.Children.Add($tip)
    }
}

function Refresh-All {
    $script:items = Get-DesktopItems
    foreach ($b in $script:layout.boxes) { Rebuild-Box $b }
}

function New-BoxUi($box) {
    $t = Theme
    $outer = New-Object System.Windows.Controls.Border
    $outer.CornerRadius = New-Object System.Windows.CornerRadius(22)
    $outer.Width = $box.w
    $outer.Height = $box.h
    $g = New-Object System.Windows.Media.LinearGradientBrush
    $g.StartPoint = New-Object System.Windows.Point(0, 0)
    $g.EndPoint = New-Object System.Windows.Point(0.35, 1)
    $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($t.boxBg), 0)))
    $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($t.boxBg2), 1)))
    $outer.Background = $g
    $outer.BorderBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($t.border))
    $outer.BorderThickness = New-Object System.Windows.Thickness(1)
    $eff = New-Object System.Windows.Media.Effects.DropShadowEffect
    $eff.BlurRadius = 26
    $eff.ShadowDepth = 6
    $eff.Opacity = 0.55
    $eff.Color = [System.Windows.Media.ColorConverter]::ConvertFromString($t.shadow)
    $outer.Effect = $eff

    $grid = New-Object System.Windows.Controls.Grid
    $r1 = New-Object System.Windows.Controls.RowDefinition
    $r1.Height = New-Object System.Windows.GridLength(44)
    $r2 = New-Object System.Windows.Controls.RowDefinition
    $r2.Height = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    [void]$grid.RowDefinitions.Add($r1)
    [void]$grid.RowDefinitions.Add($r2)

    $hdr = New-Object System.Windows.Controls.Grid
    $hdr.Background = [System.Windows.Media.Brushes]::Transparent
    $hdr.Margin = New-Object System.Windows.Thickness(18, 0, 12, 0)

    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = $box.name
    $title.FontFamily = $script:font
    $title.FontSize = 14
    $title.FontWeight = 'Bold'
    $title.VerticalAlignment = 'Center'
    $title.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($t.title))
    [void]$hdr.Children.Add($title)

    $count = New-Object System.Windows.Controls.TextBlock
    $count.FontFamily = $script:font
    $count.FontSize = 11
    $count.HorizontalAlignment = 'Right'
    $count.VerticalAlignment = 'Center'
    $count.Margin = New-Object System.Windows.Thickness(0, 0, 16, 0)
    $count.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($t.sub))
    [void]$hdr.Children.Add($count)

    [System.Windows.Controls.Grid]::SetRow($hdr, 0)
    [void]$grid.Children.Add($hdr)

    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = 'Auto'
    $sv.HorizontalScrollBarVisibility = 'Disabled'
    $sv.Margin = New-Object System.Windows.Thickness(12, 0, 6, 12)
    $panel = New-Object System.Windows.Controls.WrapPanel
    $panel.Orientation = 'Horizontal'
    $sv.Content = $panel
    [System.Windows.Controls.Grid]::SetRow($sv, 1)
    [void]$grid.Children.Add($sv)

    $outer.Child = $grid
    [System.Windows.Controls.Canvas]::SetLeft($outer, $box.x)
    [System.Windows.Controls.Canvas]::SetTop($outer, $box.y)
    [void]$canvas.Children.Add($outer)

    $script:boxUi[$box.name] = @{ Root = $outer; Panel = $panel; Count = $count; Title = $title }

    # 拖动移动
    $hdr.Add_MouseLeftButtonDown({
        param($s, $e)
        $u = $script:boxUi[$box.name]
        $p = $e.GetPosition($canvas)
        $script:dragBox = @{ Name = $box.name; Ox = $p.X - [System.Windows.Controls.Canvas]::GetLeft($u.Root); Oy = $p.Y - [System.Windows.Controls.Canvas]::GetTop($u.Root) }
        $hdr.CaptureMouse()
        $e.Handled = $true
    })
    $hdr.Add_MouseMove({
        param($s, $e)
        if (-not $script:dragBox) { return }
        if ($script:dragBox.Name -ne $box.name) { return }
        if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
        $p = $e.GetPosition($canvas)
        $x = $p.X - $script:dragBox.Ox
        $y = $p.Y - $script:dragBox.Oy
        if ($x -lt 0) { $x = 0 }
        if ($y -lt 0) { $y = 0 }
        [System.Windows.Controls.Canvas]::SetLeft($script:boxUi[$box.name].Root, $x)
        [System.Windows.Controls.Canvas]::SetTop($script:boxUi[$box.name].Root, $y)
        $box.x = $x; $box.y = $y
    })
    $hdr.Add_MouseLeftButtonUp({
        param($s, $e)
        if ($hdr.IsMouseCaptured) { $hdr.ReleaseMouseCapture() }
        if ($script:dragBox) { $script:dragBox = $null; Save-Layout }
    })
    $hdr.Add_MouseRightButtonUp({
        param($s, $e)
        $cm = New-Object System.Windows.Controls.ContextMenu
        $m1 = New-Object System.Windows.Controls.MenuItem; $m1.Header = '重命名盒子'
        $m1.Add_Click({
            $new = [Microsoft.VisualBasic.Interaction]::InputBox('盒子名称：', '重命名', $box.name)
            if ($new -and $new -ne $box.name) {
                $old = $box.name
                $box.name = $new
                $script:boxUi[$new] = $script:boxUi[$old]
                $script:boxUi.Remove($old)
                $title.Text = $new
                Save-Layout
            }
        })
        [void]$cm.Items.Add($m1)
        $m2 = New-Object System.Windows.Controls.MenuItem; $m2.Header = '收起 / 展开'
        $m2.Add_Click({
            $u = $script:boxUi[$box.name]
            if ($u.Root.Height -gt 52) { $u.Root.Height = 44 } else { $u.Root.Height = $box.h }
        })
        [void]$cm.Items.Add($m2)
        $m3 = New-Object System.Windows.Controls.MenuItem; $m3.Header = '清空本盒子'
        $m3.Add_Click({ $box.items = @(); Save-Layout; Refresh-All })
        [void]$cm.Items.Add($m3)
        [void]$cm.Items.Add((New-Object System.Windows.Controls.Separator))
        $m4 = New-Object System.Windows.Controls.MenuItem; $m4.Header = '删除盒子'
        $m4.Add_Click({
            $r = [System.Windows.MessageBox]::Show('盒子里的图标会回到「常用软件」，确定删除？', '删除盒子', 'YesNo', 'Question')
            if ($r -eq 'Yes') {
                $back = $box.items
                $script:layout.boxes = @($script:layout.boxes | Where-Object { $_.name -ne $box.name })
                foreach ($p in $back) {
                    foreach ($b in $script:layout.boxes) { if ($b.name -eq '常用软件') { $b.items = @($b.items) + $p } }
                }
                $canvas.Children.Remove($script:boxUi[$box.name].Root)
                $script:boxUi.Remove($box.name)
                Save-Layout
                Refresh-All
            }
        })
        [void]$cm.Items.Add($m4)
        $cm.IsOpen = $true
        $e.Handled = $true
    })

    # 接受拖放
    $outer.AllowDrop = $true
    $outer.Add_DragOver({
        param($s, $e)
        if ($e.Data.GetDataPresent('GlassDeskItem')) { $e.Effects = 'Move' } else { $e.Effects = 'None' }
        $e.Handled = $true
    })
    $outer.Add_Drop({
        param($s, $e)
        $path = $e.Data.GetData('GlassDeskItem')
        if (-not $path) { return }
        $item = $script:items | Where-Object { $_.Path -eq $path } | Select-Object -First 1
        if ($item) { Move-ItemToBox $item $box.name }
        $e.Handled = $true
    })

    # 缩放把手
    $thumb = New-Object System.Windows.Controls.Primitives.Thumb
    $thumb.Width = 16; $thumb.Height = 16
    $thumb.Cursor = 'SizeNWSE'
    $thumb.Background = [System.Windows.Media.Brushes]::Transparent
    $thumb.Template = New-Object System.Windows.Controls.ControlTemplate([System.Windows.Controls.Primitives.Thumb])
    $tf = New-Object System.Windows.FrameworkElementFactory([System.Windows.Shapes.Path])
    $tf.SetValue([System.Windows.Shapes.Path]::DataProperty, [System.Windows.Media.Geometry]::Parse('M 8,1 L 15,1 L 15,8 M 8,6 L 13,6 L 13,11'))
    $tf.SetValue([System.Windows.Shapes.Path]::StrokeProperty, (New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($t.sub))))
    $tf.SetValue([System.Windows.Shapes.Path]::StrokeThicknessProperty, 1.4)
    $tt = New-Object System.Windows.Controls.ControlTemplate
    $tt.VisualTree = $tf
    $thumb.Template = $tt
    [void]$canvas.Children.Add($thumb)
    [System.Windows.Controls.Canvas]::SetLeft($thumb, $box.x + $box.w - 20)
    [System.Windows.Controls.Canvas]::SetTop($thumb, $box.y + $box.h - 20)
    $script:boxUi[$box.name].Thumb = $thumb

    $thumb.Add_DragDelta({
        param($s, $e)
        $w = $box.w + $e.HorizontalChange
        $h = $box.h + $e.VerticalChange
        if ($w -lt 240) { $w = 240 }
        if ($h -lt 120) { $h = 120 }
        $box.w = $w; $box.h = $h
        $outer.Width = $w; $outer.Height = $h
        [System.Windows.Controls.Canvas]::SetLeft($thumb, $box.x + $w - 20)
        [System.Windows.Controls.Canvas]::SetTop($thumb, $box.y + $h - 20)
    })
    $thumb.Add_DragCompleted({
        param($s, $e)
        Save-Layout
    })

    return $outer
}

foreach ($b in $script:layout.boxes) { [void](New-BoxUi $b) }
foreach ($b in $script:layout.boxes) { Rebuild-Box $b }

# ---------- 空白处右键 ----------
$canvas.Add_MouseRightButtonUp({
    param($s, $e)
    if ($e.Handled) { return }
    $cm = New-Object System.Windows.Controls.ContextMenu
    $m1 = New-Object System.Windows.Controls.MenuItem; $m1.Header = '新建盒子'
    $m1.Add_Click({
        $n = [Microsoft.VisualBasic.Interaction]::InputBox('盒子名称：', '新建盒子', '新盒子')
        if (-not $n) { return }
        $nb = @{ name = $n; x = 700; y = 500; w = 380; h = 240; items = @() }
        $script:layout.boxes = @($script:layout.boxes) + $nb
        [void](New-BoxUi $nb)
        Save-Layout
    })
    [void]$cm.Items.Add($m1)
    $m2 = New-Object System.Windows.Controls.MenuItem; $m2.Header = '重新整理（按类型归类）'
    $m2.Add_Click({
        foreach ($b in $script:layout.boxes) { $b.items = @() }
        Sync-Items
        Save-Layout
        Refresh-All
    })
    [void]$cm.Items.Add($m2)
    $m3 = New-Object System.Windows.Controls.MenuItem; $m3.Header = '刷新'
    $m3.Add_Click({ Refresh-All })
    [void]$cm.Items.Add($m3)
    $m4 = New-Object System.Windows.Controls.MenuItem; $m4.Header = '切换深色 / 浅色玻璃'
    $m4.Add_Click({
        if ($script:layout.style -eq 'dark') { $script:layout.style = 'light' } else { $script:layout.style = 'dark' }
        Save-Layout
        [void][System.Windows.MessageBox]::Show('风格已切换，重新打开桌面整理后生效。', 'GlassDesk')
    })
    [void]$cm.Items.Add($m4)
    [void]$cm.Items.Add((New-Object System.Windows.Controls.Separator))
    $m5 = New-Object System.Windows.Controls.MenuItem; $m5.Header = '退出并恢复桌面图标'
    $m5.Add_Click({ $win.Close() })
    [void]$cm.Items.Add($m5)
    $cm.IsOpen = $true
})

# ---------- 窗体属性：不抢焦点 + 沉到最底层 ----------
$win.Add_SourceInitialized({
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
    $ex = [FenceNative]::GetWindowLong($h, -20)
    $ex = $ex -bor 0x08000000 -bor 0x00000080   # WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
    [void][FenceNative]::SetWindowLong($h, -20, $ex)
    [void][FenceNative]::SetWindowPos($h, [IntPtr]1, 0, 0, 0, 0, 0x0013)
})

# ---------- 隐藏系统桌面图标 ----------
$script:lvHidden = $false
function Hide-DesktopIcons {
    $lv = [FenceNative]::ListView()
    if ($lv -ne [IntPtr]::Zero -and [FenceNative]::IsWindowVisible($lv)) {
        [void][FenceNative]::ShowWindow($lv, 0)
        $script:lvHidden = $true
    }
}
function Show-DesktopIcons {
    if (-not $script:lvHidden) { return }
    $lv = [FenceNative]::ListView()
    if ($lv -ne [IntPtr]::Zero) { [void][FenceNative]::ShowWindow($lv, 5) }
    $script:lvHidden = $false
}

# ---------- 启动 ----------
$app = New-Object System.Windows.Application
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
$win.Add_Loaded({
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
    [void][FenceNative]::SetWindowPos($h, [IntPtr]1, 0, 0, 0, 0, 0x0013)
    $pg = [FenceNative]::FindWindow('Progman', $null)
    if ($pg -ne [IntPtr]::Zero) { [void][FenceNative]::SetWindowPos($pg, $h, 0, 0, 0, 0, 0x0013) }
    Hide-DesktopIcons
    # 定时保持「在桌面之上、在其他窗口之下」
    $script:tm = New-Object System.Windows.Threading.DispatcherTimer
    $script:tm.Interval = [TimeSpan]::FromSeconds(3)
    $script:tm.Add_Tick({
        try {
            $h2 = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
            [void][FenceNative]::SetWindowPos($h2, [IntPtr]1, 0, 0, 0, 0, 0x0013)
            $pg2 = [FenceNative]::FindWindow('Progman', $null)
            if ($pg2 -ne [IntPtr]::Zero) { [void][FenceNative]::SetWindowPos($pg2, $h2, 0, 0, 0, 0, 0x0013) }
        } catch { }
    })
    $script:tm.Start()
})
$script:win = $win
try {
    $app.Run($win)
} catch {
    ($_ | Out-String) | Set-Content -LiteralPath (Join-Path $PACK 'fence_crash.log') -Encoding UTF8
    ($_.ScriptStackTrace) | Add-Content -LiteralPath (Join-Path $PACK 'fence_crash.log') -Encoding UTF8
} finally {
    Show-DesktopIcons
    try { [void]$script:mutex.ReleaseMutex() } catch { }
}