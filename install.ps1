# 安装：powershell -ExecutionPolicy Bypass -File install.ps1 -Target '要存到的文件夹'
# 看状态：加 -Status    卸载：加 -Uninstall（目标文件夹里的东西一样不动）
param([string]$Target = '', [switch]$Status, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$Utf8 = New-Object System.Text.UTF8Encoding($false)
try { Add-Type -AssemblyName System.Security } catch { }
$Dir = Join-Path $env:LOCALAPPDATA 'PcSave'; $Task = 'PcSave 自动取文件'
function Protect([byte[]]$b) { [Security.Cryptography.ProtectedData]::Protect($b, $null, 'CurrentUser') }

if ($Uninstall) {
  Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
  if (Test-Path -LiteralPath $Dir) { Remove-Item -LiteralPath $Dir -Recurse -Force }
  '已卸载。目标文件夹里的文件都还在。'; exit 0
}
if (-not $Status) {
  if (-not $Target -or -not [IO.Path]::IsPathRooted($Target)) { throw '要写 -Target 完整路径' }
  if (-not (Test-Path -LiteralPath $Target)) { [void][IO.Directory]::CreateDirectory($Target) }
  $Target = (Get-Item -LiteralPath $Target).FullName
  [void][IO.Directory]::CreateDirectory($Dir)
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fetch.ps1') -Destination $Dir -Force
  $key = Join-Path $Dir 'key.dat'; $pub = Join-Path $Dir 'public.txt'
  if (-not (Test-Path -LiteralPath $key)) {
    # 钥匙在这台电脑上生成；私钥用 Windows 自带的加密存好，只有这个 Windows 用户能打开
    $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider 3072; $rsa.PersistKeyInCsp = $false
    [IO.File]::WriteAllBytes($key, (Protect ($Utf8.GetBytes($rsa.ToXmlString($true)))))
    [IO.File]::WriteAllText($pub, $rsa.ToXmlString($false), $Utf8)
  }
  $sha = [Security.Cryptography.SHA256]::Create(); $x = [IO.File]::ReadAllText($pub, $Utf8)
  $id = ([BitConverter]::ToString($sha.ComputeHash($Utf8.GetBytes($x))) -replace '-', '').ToLower().Substring(0, 16)
  $repo = 'longshu1224-hash/kd-board-7q4x'
  $conf = [ordered]@{ target = $Target; id = $id; wait = 5
    refs = "https://github.com/$repo.git/info/refs?service=git-upload-pack"; raw = "https://raw.githubusercontent.com/$repo/{sha}/{file}"
    sign = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'sign.xml'), $Utf8).Trim() }
  [IO.File]::WriteAllText((Join-Path $Dir 'config.json'), ($conf | ConvertTo-Json), $Utf8)
  # 用 wscript 启动，这样每小时跑的时候不会闪黑窗口
  $vbs = 'WScript.Quit CreateObject("WScript.Shell").Run("powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & Replace(WScript.ScriptFullName, "run.vbs", "fetch.ps1") & """", 0, True)'
  [IO.File]::WriteAllText((Join-Path $Dir 'run.vbs'), $vbs + "`r`n", [Text.Encoding]::ASCII)
  $act = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument ('//B //Nologo "' + (Join-Path $Dir 'run.vbs') + '"')
  $trg = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(10) -RepetitionInterval (New-TimeSpan -Hours 1)
  $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 6)
  $who = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
  [void](Register-ScheduledTask -TaskName $Task -Action $act -Trigger $trg -Settings $set -Principal $who -Description '每小时到仓库取一次新文件，核对后放进指定文件夹。' -Force)
  Start-ScheduledTask -TaskName $Task
  for ($i = 0; $i -lt 60; $i++) { Start-Sleep -Seconds 2; if ((Get-ScheduledTask -TaskName $Task).State -ne 'Running') { break } }
}
if (-not (Test-Path -LiteralPath $Dir)) { '没有安装'; exit 1 }
$info = Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue | Get-ScheduledTaskInfo
"程序文件夹：$Dir"
"目标文件夹：$(([IO.File]::ReadAllText((Join-Path $Dir 'config.json'), $Utf8) | ConvertFrom-Json).target)"
"计划任务：上次 $($info.LastRunTime)，结果 $($info.LastTaskResult)，下次 $($info.NextRunTime)"
$last = Join-Path $Dir 'last.txt'; if (Test-Path -LiteralPath $last) { "上次正常检查：$([IO.File]::ReadAllText($last).Trim())" } else { '还没有一次正常检查，看下面的日志' }
$log = Join-Path $Dir 'log.txt'; if (Test-Path -LiteralPath $log) { '日志最后几行：'; Get-Content -LiteralPath $log -Encoding UTF8 -Tail 15 }
$c = [IO.File]::ReadAllText((Join-Path $Dir 'config.json'), $Utf8) | ConvertFrom-Json
"证书编号：$($c.id)"
'公开证书（可以公开，原样抄下面一整行）：'
[IO.File]::ReadAllText((Join-Path $Dir 'public.txt'), $Utf8)
