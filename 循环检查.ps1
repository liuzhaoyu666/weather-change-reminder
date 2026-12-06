# 备用/默认方式：常驻循环（没有管理员权限时用这个）
#   · 只允许一个实例：重复启动会自动退出
#   · 每一轮都包了 try/catch，单轮失败不会把循环带走
#   · 启动/异常都会往 state\run.log 写心跳，方便确认它还活着
# 想换成更可靠的"计划任务"模式，请以管理员身份运行 安装定时任务.ps1。
param(
    [int]$IntervalSeconds = 300   # 默认 5 分钟
)

$ErrorActionPreference = 'SilentlyContinue'
$main     = Join-Path $PSScriptRoot '晴天提醒.ps1'
$ps51     = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$StateDir = Join-Path $PSScriptRoot 'state'
$LogFile  = Join-Path $StateDir 'run.log'

if (-not (Test-Path -LiteralPath $main)) { exit 1 }
if ($IntervalSeconds -lt 60) { $IntervalSeconds = 60 }   # 别把 Open-Meteo 打爆

# 同一时刻只跑一个循环
try {
    $loopMutex = New-Object System.Threading.Mutex($false, 'Local\SunnyAlertLoop')
    if (-not $loopMutex.WaitOne(0)) { exit 0 }
} catch [System.Threading.AbandonedMutexException] {
} catch { }

function Write-Heartbeat([string]$msg) {
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        Add-Content -LiteralPath $LogFile -Value ("{0}  [心跳 PID $PID] $msg" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
    } catch { }
}

Write-Heartbeat '循环启动'

while ($true) {
    try {
        # 2>&1 把子进程的 stderr 也收进来，避免在隐藏窗口里堆积
        & $ps51 -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $main 2>&1 | Out-Null
    } catch {
        Write-Heartbeat "本轮执行异常：$($_.Exception.Message)"
    }
    # 任何异常都不能让循环跑飞，睡一觉继续下一轮
    try { Start-Sleep -Seconds $IntervalSeconds } catch { Start-Sleep -Seconds 60 }
}
