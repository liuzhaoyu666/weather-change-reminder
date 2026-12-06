param(
    [double]$Lat = 28.170272,
    [double]$Lon = 112.930716,
    [string]$City = '长沙',
    [int]$Hours = 6,             # 弹窗底部展示未来几个小时
    [switch]$IncludeFewClouds,   # "少云/大致晴"也算晴天（影响标题是否用"天晴了"）
    [switch]$Force,              # 忽略"是否变化"和冷却时间，立刻提醒一次
    [switch]$Test,               # 强制弹一次预览，验证 UI
    [switch]$DryRun,             # 只输出判断结果，不弹任何东西
    [int]$CooldownMinutes = 30,  # 两次提醒的最小间隔（分钟），0 = 不限制
    [double]$TempDelta = 3,      # 气温相对上次提醒变化这么多度也算"变天"
    [int]$RainDelta = 30         # 降水概率相对上次提醒跳变这么多百分点也算"变天"
)

$ErrorActionPreference = 'Stop'
$PopupScript = Join-Path $PSScriptRoot '弹窗提醒.ps1'
$StateDir    = Join-Path $PSScriptRoot 'state'
$StateFile   = Join-Path $StateDir 'last-alert.json'
$LogFile     = Join-Path $StateDir 'run.log'
$QuietStart  = 7
$QuietEnd    = 23

# Open-Meteo 只接受 TLS 1.2+，PS 5.1 在旧系统上默认可能是 TLS 1.0，不设置会报"基础连接已经关闭"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

# 同一时刻只允许一个实例（计划任务和手动运行撞车时，后到的直接退出；进程一退锁自动释放）
try {
    $runMutex = New-Object System.Threading.Mutex($false, 'Local\SunnyAlertRun')
    if (-not $runMutex.WaitOne(0)) { exit 0 }
} catch [System.Threading.AbandonedMutexException] {
    # 上一轮异常退出留下的锁，直接接管
} catch { }

$CodeText = @{
    0 = '晴';      1 = '少云';     2 = '多云';     3 = '阴'
    45 = '雾';     48 = '雾凇'
    51 = '毛毛雨'; 53 = '毛毛雨';  55 = '毛毛雨'
    56 = '冻毛毛雨'; 57 = '冻毛毛雨'
    61 = '小雨';   63 = '中雨';    65 = '大雨'
    66 = '冻雨';   67 = '冻雨'
    71 = '小雪';   73 = '中雪';    75 = '大雪'
    77 = '雪粒'
    80 = '阵雨';   81 = '阵雨';    82 = '强阵雨'
    85 = '阵雪';   86 = '阵雪'
    95 = '雷阵雨'; 96 = '雷阵雨伴冰雹'; 99 = '雷阵雨伴冰雹'
}

function Get-CodeText([int]$code) {
    if ($CodeText.ContainsKey($code)) { return $CodeText[$code] }
    return "未知($code)"
}

# 天气码 → 图标字符 + 强调色（图标用 Segoe UI Symbol，单色可控色）
function Get-WeatherIcon([int]$code) {
    if ($code -eq 0) { return @{ Glyph = [char]::ConvertFromUtf32(0x2600); Color = '#FFC43D' } }          # ☀
    if ($code -eq 1 -or $code -eq 2) { return @{ Glyph = [char]::ConvertFromUtf32(0x26C5); Color = '#F2C14E' } }  # ⛅
    if ($code -eq 3 -or $code -eq 45 -or $code -eq 48) { return @{ Glyph = [char]::ConvertFromUtf32(0x2601); Color = '#93A0B0' } } # ☁
    if (($code -ge 51 -and $code -le 67) -or ($code -ge 80 -and $code -le 82)) { return @{ Glyph = [char]::ConvertFromUtf32(0x2614); Color = '#5AB0F5' } } # ☔
    if (($code -ge 71 -and $code -le 77) -or ($code -ge 85 -and $code -le 86)) { return @{ Glyph = [char]::ConvertFromUtf32(0x2744); Color = '#A8D8FF' } } # ❄
    if ($code -ge 95) { return @{ Glyph = [char]::ConvertFromUtf32(0x26A1); Color = '#C08CFF' } }          # ⚡
    return @{ Glyph = [char]::ConvertFromUtf32(0x2601); Color = '#93A0B0' }
}

# 按天气码给一句人话建议
function Get-Advice([int]$code) {
    if ($code -eq 0) { return '适合晒被子、开窗通风，出去走走也不错。' }
    if ($code -eq 1) { return '大致晴朗，适合晒被子、开窗通风。' }
    if ($code -eq 2) { return '云量较多，晒东西效果一般。' }
    if ($code -eq 3) { return '阴天，注意室内通风。' }
    if ($code -eq 45 -or $code -eq 48) { return '有雾，能见度低，出行注意安全。' }
    if (($code -ge 51 -and $code -le 67) -or ($code -ge 80 -and $code -le 82)) { return '有降水，出门记得带伞。' }
    if (($code -ge 71 -and $code -le 77) -or ($code -ge 85 -and $code -le 86)) { return '有雪，注意保暖防滑。' }
    if ($code -ge 95) { return '有雷雨，尽量避免户外活动。' }
    return '注意天气变化，及时调整安排。'
}

function Write-Log([string]$msg) {
    if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
    # 日志超过 512KB 就轮转一次，避免长期运行时无限增长
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 512KB) {
        Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force
    }
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"
    # 写日志失败不能影响提醒本身
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
    Write-Output $msg
}

# 自绘弹窗（唯一提醒通道，不依赖系统通知开关，一定看得见）
function Send-Popup($Data) {
    if (-not (Test-Path -LiteralPath $PopupScript)) { return 'popup-fail(找不到弹窗脚本)' }
    try {
        $jsonPath = Join-Path $env:TEMP ("sunny-popup-{0}.json" -f $PID)
        [IO.File]::WriteAllText($jsonPath, ($Data | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))

        # 用 -EncodedCommand 启动：中文路径和源码编码（BOM）都不会被破坏，也不需要改写源文件
        $cmd = ". '$($PopupScript.Replace("'", "''"))' -JsonPath '$($jsonPath.Replace("'", "''"))'"
        $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
        $p = Start-Process -FilePath 'powershell.exe' `
            -ArgumentList '-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $b64 `
            -WindowStyle Hidden -PassThru
        if (-not $p) { return 'popup-fail(进程未创建)' }
        return 'popup-ok'
    } catch {
        return "popup-fail($($_.Exception.Message))"
    }
}

function Get-Weather {
    $span = [Math]::Max(1, $Hours)
    # 15 分钟粒度：用 past/forecast 组合把序列对齐到整点（start_minutely_15 不能和 forecast_hours 同时用）
    $total15 = $span * 4
    $past15 = [int][Math]::Floor((Get-Date).Minute / 15)
    $fut15 = $total15 - $past15
    if ($fut15 -lt 1) { $fut15 = 1 }

    $url = "https://api.open-meteo.com/v1/forecast?latitude=$Lat&longitude=$Lon" +
           "&current=weather_code,temperature_2m,relative_humidity_2m,apparent_temperature" +
           "&hourly=weather_code,temperature_2m,precipitation_probability&forecast_hours=$span" +
           "&minutely_15=temperature_2m&past_minutely_15=$past15&forecast_minutely_15=$fut15" +
           "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max" +
           "&timezone=Asia%2FShanghai&forecast_days=1"
    $r = Invoke-RestMethod -Uri $url -TimeoutSec 20
    $c = [int]$r.current.weather_code

    # 逐小时摘要（日志/文案用）
    $hlist = @()
    for ($i = 0; $i -lt $r.hourly.time.Count; $i++) {
        $hc = [int]$r.hourly.weather_code[$i]
        $rain = $null
        if ($null -ne $r.hourly.precipitation_probability[$i]) { $rain = [int]$r.hourly.precipitation_probability[$i] }
        $hlist += [pscustomobject]@{
            Time = '{0}时' -f ([datetime]$r.hourly.time[$i]).Hour
            Code = $hc
            Text = Get-CodeText $hc
            Temp = [math]::Round([double]$r.hourly.temperature_2m[$i], 0)
            Rain = $rain
        }
    }

    # 15 分钟粒度的温度序列 + 整点刻度（刻度上标时间/降水概率/整数温度）
    $temps15 = @()
    $marks = @()
    for ($i = 0; $i -lt $r.minutely_15.time.Count; $i++) {
        $t = [datetime]$r.minutely_15.time[$i]
        $temps15 += [double]$r.minutely_15.temperature_2m[$i]
        if ($t.Minute -eq 0) {
            $hi = [int]($i / 4)
            $rain = ''
            if ($hi -lt $hlist.Count -and $null -ne $hlist[$hi].Rain) { $rain = "$($hlist[$hi].Rain)%" }
            $marks += [pscustomobject]@{
                Index = $i
                Time  = '{0}时' -f $t.Hour
                Rain  = $rain
            }
        }
    }

    $rainProb = $null
    if ($null -ne $r.daily.precipitation_probability_max[0]) { $rainProb = [int]$r.daily.precipitation_probability_max[0] }

    [pscustomobject]@{
        Code     = $c
        Text     = Get-CodeText $c
        Temp     = [math]::Round([double]$r.current.temperature_2m, 0)
        Feels    = [math]::Round([double]$r.current.apparent_temperature, 0)
        Humidity = [int]$r.current.relative_humidity_2m
        High     = [math]::Round([double]$r.daily.temperature_2m_max[0], 0)
        Low      = [math]::Round([double]$r.daily.temperature_2m_min[0], 0)
        RainProb = $rainProb
        Hours    = $hlist
        Chart    = [pscustomobject]@{ Temps = $temps15; Marks = $marks }
    }
}

# 记录最新一次观测 + 上一次"成功提醒过"的天气（含温度/降水概率）+ 冷却期内攒下的待补发变化
function Save-State {
    param($code, $text, $temp, $rain, $alertCode, $alertText, $alertTemp, $alertRain, $alertTime, $pending)
    if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
    $o = [pscustomobject]@{
        date        = $today
        lastCheck   = $now.ToString('HH:mm')
        code        = $code
        text        = $text
        temp        = $temp
        rain        = $rain
        alertCode   = $alertCode
        alertText   = $alertText
        alertTemp   = $alertTemp
        alertRain   = $alertRain
        alertTime   = $alertTime
        pendingCode = if ($pending) { $pending.code } else { $null }
        pendingText = if ($pending) { $pending.text } else { $null }
        pendingTemp = if ($pending) { $pending.temp } else { $null }
        pendingRain = if ($pending) { $pending.rain } else { $null }
        pendingTime = if ($pending) { $pending.time } else { $null }
        pendingDesc = if ($pending) { $pending.desc } else { $null }
    }
    try { [IO.File]::WriteAllText($StateFile, ($o | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding($false))) }
    catch { Write-Log "状态写入失败：$($_.Exception.Message)" }
}

$today = Get-Date -Format 'yyyy-MM-dd'
$now   = Get-Date
$hour  = $now.Hour

# 网络抖动就重试 3 次（5s / 10s 退避）；失败时把服务端返回的内容也记下来，方便定位 400 这类问题
$w = $null
for ($i = 1; $i -le 3; $i++) {
    try { $w = Get-Weather; break }
    catch {
        $detail = $_.Exception.Message
        $resp = $_.Exception.Response
        if ($resp) {
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream())
                $body = $sr.ReadToEnd(); $sr.Close()
                if (-not [string]::IsNullOrWhiteSpace($body)) { $detail = "$detail | $body" }
            } catch { }
        }
        if ($i -eq 3) {
            Write-Log "取天气失败（已重试 3 次）：$detail"
            exit 1
        }
        Write-Log "取天气失败第 $i 次，$((5 * $i)) 秒后重试：$detail"
        Start-Sleep -Seconds (5 * $i)
    }
}

$rainText = if ($null -ne $w.RainProb) { "降水 $($w.RainProb)%" } else { '降水 —' }
$line     = "$City $($w.Text) $($w.Temp)℃　体感 $($w.Feels)℃　湿度 $($w.Humidity)%　今日 $($w.Low)~$($w.High)℃　$rainText"
$advice   = Get-Advice $w.Code
$icon     = Get-WeatherIcon $w.Code

# 弹窗正文分两行，控制长度避免折行把建议语挤掉
$bodyLine1 = "$City  $($w.Text) $($w.Temp)℃　体感 $($w.Feels)℃　湿度 $($w.Humidity)%"
$bodyLine2 = "今日 $($w.Low)~$($w.High)℃　$rainText　· $advice"

# 点击卡片要打开的本地天气应用：提前解析好 AUMID，点击时不用等
$weatherApp = $null
try {
    $cand = Get-StartApps | Where-Object { $_.Name -match '天气|Weather' -or $_.AppID -match 'BingWeather' } | Select-Object -First 1
    if ($cand) { $weatherApp = "shell:AppsFolder\$($cand.AppID)" }
} catch { }

# 弹窗要展示的内容（分钟级折线一起打包）
$payload = [pscustomobject]@{
    title      = '今日天气'
    body       = "$bodyLine1`n$bodyLine2"
    weatherApp = $weatherApp
    glyph      = $icon.Glyph
    accent     = $icon.Color
    chart      = [pscustomobject]@{
        temps = @($w.Chart.Temps)
        marks = @($w.Chart.Marks)
    }
}

if ($Test) {
    $payload.title = '今日天气 · 预览'
    Write-Log "[测试] $line"
    $p = Send-Popup $payload
    Write-Log "[测试] $p"
    exit 0
}

if ($DryRun) {
    Write-Log "[预览] $line"
    $hoursLine = ($w.Hours | ForEach-Object { "$($_.Time) $($_.Text) $($_.Temp)℃" }) -join ' | '
    Write-Log "  未来 $($w.Hours.Count) 小时：$hoursLine"
    exit 0
}

if ($hour -lt $QuietStart -or $hour -ge $QuietEnd) {
    Write-Log "跳过：静默时段（$QuietStart-$QuietEnd 点）｜$($w.Text) $($w.Temp)℃"
    exit 0
}

# ---- 读取状态：alert* 是"上一次成功提醒过"的天气；pending* 是冷却期内被拦下、等冷却结束补发的变化 ----
$state = $null
if (Test-Path -LiteralPath $StateFile) {
    try { $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $state = $null }
}

$prevCode = $null; $prevText = $null; $prevTime = $null; $prevTemp = $null; $prevRain = $null
$pending  = $null
if ($state -and $state.date -eq $today) {
    if ($null -ne $state.alertCode) { $prevCode = [int]$state.alertCode }
    $prevText = [string]$state.alertText
    $prevTime = [string]$state.alertTime
    if ($null -ne $state.alertTemp) { $prevTemp = [double]$state.alertTemp }
    if ($null -ne $state.alertRain) { $prevRain = [double]$state.alertRain }
    if ($null -ne $state.pendingCode) {
        $pending = [pscustomobject]@{
            code = [int]$state.pendingCode
            text = [string]$state.pendingText
            temp = $state.pendingTemp
            rain = $state.pendingRain
            time = [string]$state.pendingTime
            desc = [string]$state.pendingDesc
        }
    }
}

# ---- 变化判定：天气码不同、气温突变、降水概率跳变，都算"天气变了" ----
$codeChanged = ($null -eq $prevCode) -or ($prevCode -ne $w.Code)
$tempChanged = ($null -ne $prevTemp) -and ([math]::Abs([double]$w.Temp - $prevTemp) -ge $TempDelta)
$rainChanged = ($null -ne $prevRain) -and ($null -ne $w.RainProb) -and ([math]::Abs([double]$w.RainProb - $prevRain) -ge $RainDelta)
$changed     = $codeChanged -or $tempChanged -or $rainChanged

$changeDesc = ''
if ($codeChanged) {
    if ($null -ne $prevCode) { $changeDesc = "$prevText → $($w.Text)" }
} elseif ($tempChanged) {
    $changeDesc = "气温 $([int]$prevTemp)℃ → $($w.Temp)℃"
} elseif ($rainChanged) {
    $changeDesc = "降水概率 $([int]$prevRain)% → $($w.RainProb)%"
}

$tooSoon = $false
if ($CooldownMinutes -gt 0 -and $prevTime) {
    $lastAt = $null
    try { $lastAt = [datetime]::ParseExact("$today $prevTime", 'yyyy-MM-dd HH:mm', $null) } catch { }
    if ($lastAt) { $tooSoon = (((Get-Date) - $lastAt).TotalMinutes -lt $CooldownMinutes) }
}

if (-not $Force) {
    if (-not $changed) {
        # 天气又回到"上次提醒过"的样子：之前被冷却挡下的变化就没必要再弹了，直接作废
        if ($pending) {
            Write-Log "待补发作废：天气已回到 $($w.Text) $($w.Temp)℃（之前记下的是 $($pending.desc)）"
        } else {
            Write-Log "无变化：$($w.Text) $($w.Temp)℃"
        }
        Save-State -code $w.Code -text $w.Text -temp $w.Temp -rain $w.RainProb -alertCode $prevCode -alertText $prevText -alertTemp $prevTemp -alertRain $prevRain -alertTime $prevTime -pending $null
        exit 0
    }
    if ($tooSoon) {
        # 冷却期内的变化不丢：先记下来，冷却一过、天气还是新的就补提醒
        $pending = [pscustomobject]@{ code = $w.Code; text = $w.Text; temp = $w.Temp; rain = $w.RainProb; time = $now.ToString('HH:mm'); desc = $changeDesc }
        Write-Log "变化（$changeDesc），距上次提醒不足 $CooldownMinutes 分钟，先记下，冷却结束再补"
        Save-State -code $w.Code -text $w.Text -temp $w.Temp -rain $w.RainProb -alertCode $prevCode -alertText $prevText -alertTemp $prevTemp -alertRain $prevRain -alertTime $prevTime -pending $pending
        exit 0
    }
    if ($pending) { Write-Log "冷却已结束，补发之前被挡下的变化：$changeDesc" }
}

# ---- 标题：首次 / 转晴 / 一般变化 / 强制提醒 ----
$isClear = ($w.Code -eq 0) -or ($IncludeFewClouds -and $w.Code -eq 1)
if (-not $changed) { $payload.title = '天气提醒' }
elseif ($null -eq $prevCode) { $payload.title = '今日天气' }
elseif ($codeChanged -and $isClear) { $payload.title = '天晴了' }
elseif ($changeDesc) { $payload.title = "天气变化：$changeDesc" }
else { $payload.title = "天气变化：$prevText → $($w.Text)" }

$p = Send-Popup $payload
Write-Log "已提醒：【$($w.Text) $($w.Temp)℃】$p$(if ($changeDesc) { "（$changeDesc）" } else { '' })"

# 弹窗起来才算送达；否则保留旧记录，下一轮继续重试
if ($p -eq 'popup-ok') {
    Save-State -code $w.Code -text $w.Text -temp $w.Temp -rain $w.RainProb -alertCode $w.Code -alertText $w.Text -alertTemp $w.Temp -alertRain $w.RainProb -alertTime $now.ToString('HH:mm') -pending $null
} else {
    Write-Log "提醒未送达，下次继续重试"
    Save-State -code $w.Code -text $w.Text -temp $w.Temp -rain $w.RainProb -alertCode $prevCode -alertText $prevText -alertTemp $prevTemp -alertRain $prevRain -alertTime $prevTime -pending $pending
}
