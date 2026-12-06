# 彻底停用"晴天提醒"：删除计划任务 + 旧的 Run 启动项 + 常驻循环进程
param(
    [string]$TaskName = 'SunnyWeatherAlert'
)

$ErrorActionPreference = 'SilentlyContinue'

if (Get-ScheduledTask -TaskName $TaskName) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "已删除计划任务：$TaskName"
}

$runKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
if (Get-ItemProperty -Path $runKey -Name 'SunnyWeatherAlert') {
    Remove-ItemProperty -Path $runKey -Name 'SunnyWeatherAlert' -Force
    Write-Host '已删除开机启动项 SunnyWeatherAlert'
}

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*循环检查.ps1*' } |
    ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force
        Write-Host "已结束常驻循环进程 PID $($_.ProcessId)"
    }

Write-Host '已停用。想恢复提醒就再运行 安装定时任务.ps1。'
