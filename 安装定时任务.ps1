<#
  安装"晴天提醒"的自动检查，两种模式自动选择：

    1) 计划任务（首选，需要管理员权限）
       登录后开始，每 N 分钟跑一次，跑完就退出；进程被杀/重启/睡醒都能自己再来

    2) 常驻循环（没有管理员权限时自动降级）
       写入 HKCU 的 Run 启动项，并用 WMI 拉起一个"脱离终端"的循环进程
       （父进程是 WmiPrvSE，关掉 VS Code / 终端不会把它带走）

  用法：powershell -NoProfile -ExecutionPolicy Bypass -File .\安装定时任务.ps1
        想换频率：.\安装定时任务.ps1 -IntervalMinutes 10
        想用计划任务模式：右键"以管理员身份运行"本脚本
#>
param(
    [int]$IntervalMinutes = 5,
    [string]$TaskName = 'SunnyWeatherAlert'
)

$ErrorActionPreference = 'Stop'
$main = Join-Path $PSScriptRoot '晴天提醒.ps1'
$loop = Join-Path $PSScriptRoot '循环检查.ps1'
if (-not (Test-Path -LiteralPath $main)) { throw "找不到主脚本：$main" }
if (-not (Test-Path -LiteralPath $loop)) { throw "找不到循环脚本：$loop" }

$wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
$silent = Join-Path $PSScriptRoot '静默启动.vbs'
$user   = "$env:USERDOMAIN\$env:USERNAME"
$runKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$loopCmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $loop

# 计划任务直接跑 powershell.exe 时，控制台窗口会先弹出来再被 -WindowStyle Hidden 隐藏
# （就是那个一两秒就消失的黑色空窗口）。改成由 wscript 用 Run(...,0,...) 启动，
# 窗口在进程创建时就是隐藏的，彻底没有黑窗。
$vbsText = @'
' 晴天提醒：由 wscript 以“完全隐藏”的方式启动 PowerShell
Option Explicit
Dim fso, sh, baseDir, psExe, cmd, rc
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
psExe = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
cmd = """" & psExe & """ -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & baseDir & "\晴天提醒.ps1"""
rc = sh.Run(cmd, 0, True)
WScript.Quit rc
'@
[IO.File]::WriteAllText($silent, $vbsText, (New-Object Text.UnicodeEncoding($false, $true)))

function Stop-Loop {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*循环检查.ps1*' } |
        ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            Write-Host "已结束旧的常驻循环进程 PID $($_.ProcessId)"
        }
}

function Start-LoopDetached {
    # 用 WMI 创建进程：父进程是 WmiPrvSE，不会被终端/编辑器的进程树带走
    $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $loopCmd }
    if ($r.ReturnValue -eq 0) { Write-Host "已拉起常驻循环，PID $($r.ProcessId)" }
    else { Write-Host "拉起常驻循环失败，WMI 返回码 $($r.ReturnValue)" }
}

# ---- 1. 先试计划任务 ----
$taskOk = $false
try {
    # 用 wscript + 静默启动.vbs 拉起，避免每次运行闪一下黑色控制台窗口
    $action = New-ScheduledTaskAction -Execute $wscript `
        -Argument ('//nologo "{0}"' -f $silent) `
        -WorkingDirectory $PSScriptRoot

    # 1 分钟后开始，之后每 N 分钟一次；休眠/关机错过的会在唤醒后补跑（StartWhenAvailable）
    $triggerLoop = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
        -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
        -RepetitionDuration (New-TimeSpan -Days 3650)
    $triggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $user

    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

    # Interactive = "只在用户登录时运行"，必须是这个，否则弹窗出不来
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

    Register-ScheduledTask -TaskName $TaskName `
        -Action $action -Trigger @($triggerLoop, $triggerLogon) `
        -Settings $settings -Principal $principal `
        -Description '晴天提醒：定时检查天气变化并弹窗' -Force | Out-Null
    $taskOk = $true
    Write-Host "已注册计划任务：$TaskName（每 $IntervalMinutes 分钟）"
} catch {
    Write-Host "注册计划任务失败（一般是缺管理员权限）：$($_.Exception.Message)"
}

Stop-Loop

if ($taskOk) {
    # ---- 2a. 计划任务模式：交给任务计划，删掉旧的 Run 启动项 ----
    if (Get-ItemProperty -Path $runKey -Name 'SunnyWeatherAlert' -ErrorAction SilentlyContinue) {
        Remove-ItemProperty -Path $runKey -Name 'SunnyWeatherAlert' -Force
        Write-Host '已删除旧的 Run 启动项（改由计划任务接管）'
    }
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 3
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host ("上一次运行：{0}　结果代码：0x{1:X}" -f $info.LastRunTime, $info.LastTaskResult)
    Write-Host '（0x0 = 正常，0x41301 = 正在运行）'
} else {
    # ---- 2b. 降级模式：Run 启动项 + 脱离终端的常驻循环 ----
    Set-ItemProperty -Path $runKey -Name 'SunnyWeatherAlert' -Value $loopCmd
    Write-Host '已写入开机启动项 SunnyWeatherAlert（登录后自动开始检查）'
    Start-LoopDetached
    Write-Host ''
    Write-Host '提示：想要"进程被杀也能自动恢复"的计划任务模式，请右键以【管理员身份运行】本脚本。'
}
