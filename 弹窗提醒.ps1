param(
    [string]$JsonPath = (Join-Path $env:TEMP 'sunny-popup.json')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $JsonPath)) { exit 2 }
$j = Get-Content -LiteralPath $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# 声明 DPI 感知，保证窗口坐标与屏幕尺寸同一坐标系，否则高缩放屏会跑到屏幕外
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class DpiHelper {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
try { [DpiHelper]::SetProcessDPIAware() | Out-Null } catch {}

function ConvertTo-Color([string]$hex, [System.Drawing.Color]$fallback) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return $fallback }
    try { return [System.Drawing.ColorTranslator]::FromHtml($hex) } catch { return $fallback }
}

$W = 588
$H = 288
$padX = 26

$accent    = ConvertTo-Color ([string]$j.accent) ([System.Drawing.Color]::FromArgb(255, 196, 61))
$bgTop     = [System.Drawing.Color]::FromArgb(40, 45, 55)
$bgBottom  = [System.Drawing.Color]::FromArgb(20, 24, 30)
$fgTitle   = [System.Drawing.Color]::FromArgb(246, 248, 251)
$fgBody    = [System.Drawing.Color]::FromArgb(170, 180, 194)
$fgDim     = [System.Drawing.Color]::FromArgb(122, 132, 148)
$fgRain    = [System.Drawing.Color]::FromArgb(99, 179, 237)
$lineColor = [System.Drawing.Color]::FromArgb(52, 60, 72)

$script:alertForm = New-Object System.Windows.Forms.Form
$form = $script:alertForm
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = $bgBottom
$form.Size = New-Object System.Drawing.Size($W, $H)

$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$r = 18
$path.AddArc(0, 0, $r * 2, $r * 2, 180, 90)
$path.AddArc($W - $r * 2, 0, $r * 2, $r * 2, 270, 90)
$path.AddArc($W - $r * 2, $H - $r * 2, $r * 2, $r * 2, 0, 90)
$path.AddArc(0, $H - $r * 2, $r * 2, $r * 2, 90, 90)
$form.Region = New-Object System.Drawing.Region $path

$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$posX = $wa.Right - $W - 24
$posY = $wa.Top + 24
$form.Location = New-Object System.Drawing.Point(($posX + 28), $posY)
$form.Opacity = 0

# ---------- 布局常量（图标和文字各占独立区域，互不遮挡） ----------
$icoX = $padX
$icoY = 20
$icoSize = 54
$textX = $icoX + $icoSize + 12
$textW = $W - $textX - 26 - 44    # 右侧留出 44px 给关闭按钮，避免重叠
$divY = 110
$chartTop = 146
$chartBottom = 196
$hourLabelY = 200
$rainLabelY = 216

$titleText = [string]$j.title
$tempsSeries = @($j.chart.temps)
$marksRaw = @($j.chart.marks)

# 先把折线各项坐标算好（15 分钟一个点），整点位置另外记下来做刻度
$script:points = @()
$script:marks = @()
if ($tempsSeries.Count -gt 0) {
    $nums = @($tempsSeries | ForEach-Object { [double]$_ })
    $tMin = ($nums | Measure-Object -Minimum).Minimum
    $tMax = ($nums | Measure-Object -Maximum).Maximum
    # 温差太小时以中点为心撑到 1℃ 跨度，既不贴边也不至于把曲线压平
    if (($tMax - $tMin) -lt 1) {
        $mid = ($tMax + $tMin) / 2
        $tMin = $mid - 0.5
        $tMax = $mid + 0.5
    }
    $cxLeft = $padX + 18
    $cxRight = $W - $padX - 18
    if ($nums.Count -gt 1) { $step = ($cxRight - $cxLeft) / ($nums.Count - 1) } else { $step = 0 }
    for ($k = 0; $k -lt $nums.Count; $k++) {
        $px = $cxLeft + $step * $k
        $py = $chartBottom - (($nums[$k] - $tMin) * ($chartBottom - $chartTop) / ($tMax - $tMin))
        $script:points += [pscustomobject]@{ X = [single]$px; Y = [single]$py }
    }
    foreach ($m in $marksRaw) {
        $idx = [int]$m.index
        if ($idx -ge 0 -and $idx -lt $nums.Count) {
            $script:marks += [pscustomobject]@{
                X    = $script:points[$idx].X
                Y    = $script:points[$idx].Y
                Temp = $nums[$idx]
                Time = [string]$m.time
                Rain = [string]$m.rain
            }
        }
    }
}

# 背景渐变 + 左侧强调条 + 分隔线 + 温度折线图（全部自绘）
$form.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit

        $rect = New-Object System.Drawing.Rectangle(0, 0, $W, $H)
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $bgTop, $bgBottom, 90)
        $g.FillRectangle($brush, $rect)
        $brush.Dispose()

        $accentBrush = New-Object System.Drawing.SolidBrush($accent)
        $g.FillRectangle($accentBrush, 0, 0, 5, $H)
        $accentBrush.Dispose()

        $penDiv = New-Object System.Drawing.Pen($lineColor, 1)
        $g.DrawLine($penDiv, $padX, $divY, $W - $padX, $divY)
        $penDiv.Dispose()

        $pts = @($script:points)
        if ($pts.Count -lt 1) { return }

        # 水平虚线参考线 + 整点竖向虚线
        $penGrid = New-Object System.Drawing.Pen($lineColor, 1)
        $penGrid.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
        $g.DrawLine($penGrid, $pts[0].X, $chartBottom, $pts[$pts.Count - 1].X, $chartBottom)
        if ($pts.Count -gt 1) { $g.DrawLine($penGrid, $pts[0].X, $chartTop, $pts[$pts.Count - 1].X, $chartTop) }
        foreach ($m in @($script:marks)) {
            $g.DrawLine($penGrid, $m.X, $chartTop, $m.X, $chartBottom)
        }
        $penGrid.Dispose()

        # 折线下方的半透明渐变面积
        if ($pts.Count -gt 1) {
            $poly = New-Object System.Drawing.Drawing2D.GraphicsPath
            $poly.AddLine($pts[0].X, $chartBottom, $pts[0].X, $pts[0].Y)
            for ($i = 1; $i -lt $pts.Count; $i++) {
                $poly.AddLine($pts[$i - 1].X, $pts[$i - 1].Y, $pts[$i].X, $pts[$i].Y)
            }
            $poly.AddLine($pts[$pts.Count - 1].X, $pts[$pts.Count - 1].Y, $pts[$pts.Count - 1].X, $chartBottom)
            $poly.CloseFigure()
            $fillW = [int]([Math]::Max(1, $pts[$pts.Count - 1].X - $pts[0].X))
            $fillRect = New-Object System.Drawing.Rectangle([int]$pts[0].X, $chartTop, $fillW, ($chartBottom - $chartTop + 6))
            $areaBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
                $fillRect,
                [System.Drawing.Color]::FromArgb(85, $accent),
                [System.Drawing.Color]::FromArgb(0, $accent),
                90)
            $g.FillPath($areaBrush, $poly)
            $areaBrush.Dispose()
            $poly.Dispose()
        }

        # 折线
        if ($pts.Count -gt 1) {
            $penLine = New-Object System.Drawing.Pen($accent, 2)
            $penLine.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
            $linePts = New-Object 'System.Drawing.PointF[]' $pts.Count
            for ($i = 0; $i -lt $pts.Count; $i++) { $linePts[$i] = New-Object System.Drawing.PointF($pts[$i].X, $pts[$i].Y) }
            $g.DrawLines($penLine, $linePts)
            $penLine.Dispose()
        }

        # 数据点 + 温度 / 时间 / 降水概率
        $fmtCenter = New-Object System.Drawing.StringFormat
        $fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
        $fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center
        $fontTemp = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
        $fontTime = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
        $fontRain = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
        $brTemp = New-Object System.Drawing.SolidBrush($fgTitle)
        $brTime = New-Object System.Drawing.SolidBrush($fgDim)
        $brRain = New-Object System.Drawing.SolidBrush($fgRain)
        $brDot = New-Object System.Drawing.SolidBrush($accent)
        $brCore = New-Object System.Drawing.SolidBrush($bgBottom)

        # 只在整点画圆点和文字：温度取整显示，时间 / 降水概率对齐在下方
        foreach ($m in @($script:marks)) {
            $g.FillEllipse($brDot, ($m.X - 4), ($m.Y - 4), 8, 8)
            $g.FillEllipse($brCore, ($m.X - 1.5), ($m.Y - 1.5), 3, 3)

            $g.DrawString(('{0:0}°' -f $m.Temp), $fontTemp, $brTemp,
                (New-Object System.Drawing.RectangleF(($m.X - 26), ($m.Y - 27), 52, 18)), $fmtCenter)
            $g.DrawString($m.Time, $fontTime, $brTime,
                (New-Object System.Drawing.RectangleF(($m.X - 26), $hourLabelY, 52, 16)), $fmtCenter)
            if (-not [string]::IsNullOrEmpty($m.Rain)) {
                $g.DrawString($m.Rain, $fontRain, $brRain,
                    (New-Object System.Drawing.RectangleF(($m.X - 26), $rainLabelY, 52, 16)), $fmtCenter)
            }
        }

        $fontTemp.Dispose(); $fontTime.Dispose(); $fontRain.Dispose()
        $brTemp.Dispose(); $brTime.Dispose(); $brRain.Dispose(); $brDot.Dispose(); $brCore.Dispose()
        $fmtCenter.Dispose()
    })

# 主图标（固定 54×54 的框，图标再大也不会顶到文字）
$ico = New-Object System.Windows.Forms.Label
$ico.Text = if ([string]::IsNullOrEmpty([string]$j.glyph)) { [char]::ConvertFromUtf32(0x2600) } else { [string]$j.glyph }
$ico.Font = New-Object System.Drawing.Font('Segoe UI Symbol', 26)
$ico.ForeColor = $accent
$ico.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$ico.Location = New-Object System.Drawing.Point($icoX, $icoY)
$ico.Size = New-Object System.Drawing.Size($icoSize, $icoSize)
$ico.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($ico)

# 标题：宽度固定 + 放不下就缩字号 + 兜底省略号，绝不会压到正文
$titleSize = 18
while ($titleSize -gt 11) {
    $tryFont = New-Object System.Drawing.Font('Microsoft YaHei UI', $titleSize, [System.Drawing.FontStyle]::Bold)
    $fits = ([System.Windows.Forms.TextRenderer]::MeasureText($titleText, $tryFont).Width -le ($textW - 6))
    $tryFont.Dispose()
    if ($fits) { break }
    $titleSize -= 1
}
$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = $titleText
$lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', $titleSize, [System.Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = $fgTitle
$lblTitle.AutoSize = $false
$lblTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$lblTitle.Location = New-Object System.Drawing.Point($textX, 22)
$lblTitle.Size = New-Object System.Drawing.Size($textW, 32)
$lblTitle.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($lblTitle)

# 正文两行：右上角的 × 在更上面，正文可以一直排到右边缘；放不下就自动缩字号，避免被截断
$bodyLines = ([string]$j.body) -split "`n"
$subW = $W - $textX - 26

function Get-FittedFont([string]$text, [double]$startSize, [double]$minSize, [int]$maxWidth) {
    $size = $startSize
    while ($size -gt $minSize) {
        $f = New-Object System.Drawing.Font('Microsoft YaHei UI', $size)
        $w = [System.Windows.Forms.TextRenderer]::MeasureText($text, $f).Width
        $f.Dispose()
        if ($w -le $maxWidth) { break }
        $size = [Math]::Round($size - 0.5, 1)
    }
    return (New-Object System.Drawing.Font('Microsoft YaHei UI', $size))
}

$lblSub1 = New-Object System.Windows.Forms.Label
$lblSub1.Text = [string]$bodyLines[0]
$lblSub1.Font = Get-FittedFont $lblSub1.Text 9.5 7.5 ($subW - 4)
$lblSub1.ForeColor = $fgBody
$lblSub1.AutoSize = $false
$lblSub1.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$lblSub1.Location = New-Object System.Drawing.Point(($textX + 2), 58)
$lblSub1.Size = New-Object System.Drawing.Size($subW, 20)
$lblSub1.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($lblSub1)

$lblSub2 = New-Object System.Windows.Forms.Label
$lblSub2.Text = if ($bodyLines.Count -ge 2) { [string]$bodyLines[1] } else { '' }
$lblSub2.Font = Get-FittedFont $lblSub2.Text 9.5 7.5 ($subW - 4)
$lblSub2.ForeColor = $fgBody
$lblSub2.AutoSize = $false
$lblSub2.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$lblSub2.Location = New-Object System.Drawing.Point(($textX + 2), 80)
$lblSub2.Size = New-Object System.Drawing.Size($subW, 20)
$lblSub2.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($lblSub2)

# 底部提示 + 右上角关闭按钮
$hint = New-Object System.Windows.Forms.Label
$hint.Text = '点击卡片打开天气应用'
$hint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$hint.ForeColor = $fgDim
$hint.AutoSize = $true
$hint.Location = New-Object System.Drawing.Point($padX, ($H - 28))
$hint.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($hint)

$btnClose = New-Object System.Windows.Forms.Label
$btnClose.Text = '×'
$btnClose.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 13)
$btnClose.ForeColor = $fgDim
$btnClose.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$btnClose.Size = New-Object System.Drawing.Size(28, 28)
$btnClose.Location = New-Object System.Drawing.Point(($W - 28 - 14), 12)
$btnClose.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($btnClose)
$btnClose.BringToFront()

# 淡入 + 从右侧轻滑入
$script:fade = New-Object System.Windows.Forms.Timer
$script:fade.Interval = 12
$script:fade.Add_Tick({
        $script:alertForm.Opacity = [Math]::Min(1.0, $script:alertForm.Opacity + 0.12)
        if ($script:alertForm.Left -gt $posX) { $script:alertForm.Left = [Math]::Max($posX, $script:alertForm.Left - 4) }
        if ($script:alertForm.Opacity -ge 1) {
            $script:alertForm.Opacity = 1
            $script:alertForm.Left = $posX
            $script:fade.Stop()
        }
    })
$script:fade.Start()

$script:alertTimer = New-Object System.Windows.Forms.Timer
$script:alertTimer.Interval = 15000
$script:alertTimer.Add_Tick({
        $script:alertTimer.Stop()
        $script:alertForm.Close()
    })
$script:alertTimer.Start()

# 点卡片 → 打开本地"天气"应用；点右上角 × → 只关闭
$openWeather = {
    $targets = @()
    if (-not [string]::IsNullOrWhiteSpace([string]$j.weatherApp)) { $targets += [string]$j.weatherApp }
    $targets += 'ms-weather:'
    $targets += 'https://www.msn.cn/zh-cn/weather/forecast'
    foreach ($t in $targets) {
        try {
            Start-Process $t -ErrorAction Stop
            break
        } catch { }
    }
    $script:alertForm.Close()
}
$form.Add_Click($openWeather)
foreach ($c in $form.Controls) {
    if ($c -ne $btnClose) { $c.Add_Click($openWeather) }
}
$btnClose.Add_Click({ $script:alertForm.Close() })

$diag = Join-Path $env:TEMP 'sunny-popup-diag.txt'
$diagLine = "$(Get-Date -Format 'HH:mm:ss')  W=$W H=$H  pos=($posX,$posY)  hours=$(@($j.hours).Count)  title=$titleText  bounds=$($form.Bounds)  screens=$([System.Windows.Forms.Screen]::AllScreens.Count)"
[IO.File]::WriteAllText($diag, $diagLine, (New-Object Text.UTF8Encoding($false)))

$form.ShowDialog() | Out-Null
