# 自动取文件：到公开仓库看有没有新的一次，核对签名，解开，放进目标文件夹。
# 只新增文件，或更新自己放进去而且没人改过的文件。不删除、不运行取到的任何东西。
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Root = $PSScriptRoot
$Utf8 = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
try { Add-Type -AssemblyName System.Security } catch { }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function P([string]$n) { Join-Path $Root $n }
function Lines([string]$n) { if ([IO.File]::Exists((P $n))) { @([IO.File]::ReadAllLines((P $n), $Utf8) | Where-Object { $_ }) } else { @() } }
function Add([string]$n, [string]$s) { [IO.File]::AppendAllText((P $n), $s + "`r`n", $Utf8) }
function Log([string]$s) { $t = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $s; Write-Output $t; Add 'log.txt' $t }
function Hex([byte[]]$b) { ([BitConverter]::ToString($b) -replace '-', '').ToLower() }
function HashFile([string]$p) {
  $s = [Security.Cryptography.SHA256]::Create(); $f = New-Object IO.FileStream($p, 'Open', 'Read', 'ReadWrite')
  try { Hex $s.ComputeHash($f) } finally { $f.Dispose(); $s.Dispose() }
}
function Unprotect([byte[]]$b) { [Security.Cryptography.ProtectedData]::Unprotect($b, $null, 'CurrentUser') }

function Open-Web([string]$url, [long]$from) {
  $r = [Net.HttpWebRequest][Net.WebRequest]::Create($url)
  $r.UserAgent = 'pc-save/1'; $r.Timeout = 30000; $r.ReadWriteTimeout = 60000; $r.KeepAlive = $false
  if ($from -gt 0) { $r.AddRange($from) }
  $r.GetResponse()
}
function Get-Text([string]$url) {
  $a = Open-Web $url 0
  try { $d = New-Object IO.StreamReader($a.GetResponseStream(), $Utf8); $d.ReadToEnd() } finally { $a.Close() }
}
# 下载一个文件，断了下次接着下；大小和校验值都对才算数
function Get-Part([string]$sha, [string]$name, [string]$out, [long]$size, [string]$hash) {
  if ([IO.File]::Exists($out) -and (New-Object IO.FileInfo($out)).Length -eq $size -and (HashFile $out) -eq $hash) { return }
  $tmp = $out + '.dl'
  foreach ($try in 1..4) {
    try {
      $have = 0L; if ([IO.File]::Exists($tmp)) { $have = (New-Object IO.FileInfo($tmp)).Length }
      if ($have -ge $size) { [IO.File]::Delete($tmp); $have = 0L }
      $a = Open-Web ($Conf.raw.Replace('{sha}', $sha).Replace('{file}', $name)) $have
      try {
        $mode = 'Create'; if ($have -gt 0 -and [int]$a.StatusCode -eq 206) { $mode = 'Append' } else { $have = 0L }
        $i = $a.GetResponseStream(); $o = New-Object IO.FileStream($tmp, $mode)
        try {
          $buf = New-Object byte[] 262144; $sum = $have
          while (($n = $i.Read($buf, 0, $buf.Length)) -gt 0) { $sum += $n; if ($sum -gt $size) { throw '比说好的大' }; $o.Write($buf, 0, $n) }
        } finally { $o.Dispose(); $i.Dispose() }
      } finally { $a.Close() }
      if ((New-Object IO.FileInfo($tmp)).Length -lt $size) { throw '没下完' }
      if ((HashFile $tmp) -ne $hash) { [IO.File]::Delete($tmp); throw '校验值不对' }
      Move-Item -LiteralPath $tmp -Destination $out -Force; return
    } catch { $err = $_.Exception.Message; if ($try -lt 4) { Start-Sleep -Seconds ($Conf.wait * $try) } }
  }
  throw "WAIT 下载没成功：$err"
}

function Test-Name([string]$p) {
  if ($p.Length -gt 160 -or $p -match '[\\:*?"<>|\x00-\x1f]' -or $p.StartsWith('/')) { return $false }
  foreach ($s in $p.Split('/')) {
    if ($s -eq '' -or $s.StartsWith('.') -or $s -match '[. ]$' -or $s -match '^(con|prn|aux|nul|com\d|lpt\d)(\.|$)' -or $s -match '^(desktop\.ini|autorun\.inf|thumbs\.db)$') { return $false }
  }
  return ($p -notmatch '\.(exe|com|scr|msi|bat|cmd|ps1|vbs|vbe|jse|wsf|hta|lnk|url|reg|pif|cpl|dll)$')
}
function Note([string[]]$l) {
  $f = Join-Path $Conf.target '更新记录.txt'
  try {
    if (-not [IO.File]::Exists($f)) { [IO.File]::WriteAllText($f, "自动存进来的东西，每次在最下面加几行。`r`n`r`n", (New-Object Text.UTF8Encoding($true))) }
    [IO.File]::AppendAllText($f, ($l -join "`r`n") + "`r`n`r`n", $Utf8)
  } catch { Log ('更新记录写不进去：' + $_.Exception.Message) }
}

# 把解开的一个文件放进目标文件夹。返回放成的名字；没变就返回空
function Put($entry, [string]$rel, [string]$hash, [int]$num) {
  $old = $State[$rel]
  if ($old -and $old.num -gt $num) { return '' }
  $dir = $Conf.target; $seg = $rel.Split('/')
  for ($k = 0; $k -lt $seg.Count - 1; $k++) {
    $dir = Join-Path $dir $seg[$k]
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    if ((New-Object IO.DirectoryInfo($dir)).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "WAIT 文件夹是链接，不往里写：$dir" }
  }
  $name = $seg[-1]; $dst = Join-Path $dir $name; $key = $rel
  if ([IO.File]::Exists($dst)) {
    $now = HashFile $dst
    if ($now -eq $hash) { Set-State $rel $hash $num; return '' }
    if (-not $old -or $old.hash -ne $now) {
      # 她自己放的或改过的：不动，另存一个带日期的名字
      $b = [IO.Path]::GetFileNameWithoutExtension($name); $x = [IO.Path]::GetExtension($name); $d = (Get-Date).ToString('yyyy-MM-dd'); $c = 1
      do {
        $name = $b + '（新版 ' + $d + $(if ($c -gt 1) { "-$c" }) + '）' + $x; $dst = Join-Path $dir $name; $c++
        if ([IO.File]::Exists($dst) -and (HashFile $dst) -eq $hash) { return '' }
      } while ([IO.File]::Exists($dst))
      $key = ''
    }
  } elseif ([IO.Directory]::Exists($dst)) { throw "WAIT 同名的文件夹挡住了：$rel" }
  $tmp = $dst + '.取件中'
  $i = $entry.Open()
  try { $o = New-Object IO.FileStream($tmp, 'Create'); try { $i.CopyTo($o) } finally { $o.Dispose() } } finally { $i.Dispose() }
  if ((HashFile $tmp) -ne $hash) { [IO.File]::Delete($tmp); throw "BAD 解开后校验值不对：$rel" }
  try { if ([IO.File]::Exists($dst)) { [IO.File]::Delete($dst) }; [IO.File]::Move($tmp, $dst) }
  catch { try { [IO.File]::Delete($tmp) } catch { }; throw "WAIT 文件正在用，下次再换：$rel" }
  if ($key) { Set-State $rel $hash $num }
  return $name
}
function Set-State([string]$rel, [string]$hash, [int]$num) { $State[$rel] = @{ hash = $hash; num = $num }; Add 'state.tsv' "$num`t$hash`t$rel" }

# 处理一次交付
function Take([int]$num, $refs) {
  $t = P "tmp/$num"; [void][IO.Directory]::CreateDirectory($t); $sha = $refs["$num"]
  try { $head = Get-Text ($Conf.raw.Replace('{sha}', $sha).Replace('{file}', 'head.txt')); $sig = Get-Text ($Conf.raw.Replace('{sha}', $sha).Replace('{file}', 'head.sig')) } catch { throw ('WAIT 连不上：' + $_.Exception.Message) }
  $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider; $rsa.PersistKeyInCsp = $false; $rsa.FromXmlString($Conf.sign)
  $ok = $false; try { $ok = $rsa.VerifyData($Utf8.GetBytes($head), 'SHA256', [Convert]::FromBase64String($sig.Trim())) } catch { }
  if (-not $ok) { throw 'BAD 签名不对' }
  $h = @{}; $parts = @()
  foreach ($l in $head.Split("`n")) { if ($l) { $v = $l.Split(' '); if ($v[0] -eq 'part') { $parts += , $v } else { $h[$v[0]] = $v[1] } } }
  if ($h.pc -ne "$num") { throw 'BAD 编号不对' }
  if ($h.to -ne $Conf.id) { Log "第 $num 次不是给这台电脑的，跳过"; return }
  $sum = 0L; foreach ($v in $parts) { $sum += [long]$v[2] }
  foreach ($d in $Root, $Conf.target) {
    $q = [IO.Path]::GetPathRoot($d); if ($q -match '^[A-Za-z]:') { if ((New-Object IO.DriveInfo($q)).AvailableFreeSpace -lt 3 * $sum + 500MB) { throw "WAIT $q 盘空间不够" } }
  }
  for ($k = 1; $k -le $parts.Count; $k++) { if ($k -gt 1 -and -not $refs["$num.$k"]) { throw 'WAIT 这一次还没传完' } }
  for ($k = 1; $k -le $parts.Count; $k++) { $r = "$num"; if ($k -gt 1) { $r = "$num.$k" }; Get-Part $refs[$r] 'part.bin' (Join-Path $t "$k.bin") ([long]$parts[$k - 1][2]) $parts[$k - 1][1] }
  # 用只存在这台电脑上的私钥解开
  $zip = Join-Path $t 'all.zip'; $me = New-Object Security.Cryptography.RSACryptoServiceProvider; $me.PersistKeyInCsp = $false
  $me.FromXmlString($Utf8.GetString((Unprotect ([IO.File]::ReadAllBytes((P 'key.dat'))))))
  $aes = [Security.Cryptography.Aes]::Create(); $aes.KeySize = 256; $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'
  $aes.Key = $me.Decrypt([Convert]::FromBase64String($h.key), $true); $aes.IV = [Convert]::FromBase64String($h.iv)
  $o = New-Object IO.FileStream($zip, 'Create'); $c = New-Object Security.Cryptography.CryptoStream($o, $aes.CreateDecryptor(), 'Write')
  try { for ($k = 1; $k -le $parts.Count; $k++) { $i = New-Object IO.FileStream((Join-Path $t "$k.bin"), 'Open', 'Read'); try { $i.CopyTo($c, 1048576) } finally { $i.Dispose() } }; $c.FlushFinalBlock() } finally { $c.Dispose(); $o.Dispose() }
  $z = [IO.Compression.ZipFile]::Open($zip, 'Read', $Utf8)
  try {
    $m = @{}; foreach ($e in $z.Entries) { $m[$e.FullName] = $e }
    $rd = New-Object IO.StreamReader($m['.list'].Open(), $Utf8); try { $list = @($rd.ReadToEnd().Split("`n") | Where-Object { $_ }) } finally { $rd.Dispose() }
    $title = $list[0]; $todo = @()
    foreach ($l in $list[1..($list.Count - 1)]) { $v = $l.Split("`t"); if (-not (Test-Name $v[1]) -or -not $m[$v[1]]) { throw ('BAD 名字不允许：' + $v[1]) }; $todo += , $v }
    $new = @(); $wait = ''
    foreach ($v in $todo) {
      try { $n = Put $m[$v[1]] $v[1] $v[0] $num; if ($n) { $new += (($v[1] -replace '[^/]*$', '') + $n) } }
      catch { if ($_.Exception.Message -like 'BAD*') { throw }; $wait = $_.Exception.Message }
    }
  } finally { $z.Dispose() }
  if ($new.Count) {
    $show = @($new | Select-Object -First 12 | ForEach-Object { '    ' + $_.Replace('/', '\') }); if ($new.Count -gt 12) { $show += "    …… 一共 $($new.Count) 个文件" }
    Note (@((Get-Date).ToString('yyyy-MM-dd HH:mm') + '  ' + $title) + $show)
  }
  Log "第 $num 次：放好 $($new.Count) 个，共 $($todo.Count) 个"
  if ($wait) { if ($wait -notlike 'WAIT*') { $wait = "WAIT $wait" }; throw $wait }
}

$lock = New-Object Threading.Mutex($false, 'pc-save-fetch'); $got = $false
try { $got = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $got = $true }
if (-not $got) { Write-Output '上一次还没跑完'; exit 0 }
$code = 0
try {
  $Conf = [IO.File]::ReadAllText((P 'config.json'), $Utf8) | ConvertFrom-Json
  $l = Lines 'log.txt'; if ($l.Count -gt 3000) { [IO.File]::WriteAllLines((P 'log.txt'), [string[]]$l[-1500..-1], $Utf8) }
  if (-not [IO.Directory]::Exists($Conf.target)) { Log ('目标文件夹不在：' + $Conf.target); exit 1 }
  $State = @{}; foreach ($l in Lines 'state.tsv') { $v = $l.Split("`t"); $State[$v[2]] = @{ hash = $v[1]; num = [int]$v[0] } }
  $done = @{}; foreach ($l in Lines 'done.txt') { $done[$l] = 1 }
  $bad = @{}; foreach ($l in Lines 'bad.txt') { $bad[$l] = 1 }
  try {
    $txt = Get-Text $Conf.refs; if ($txt -notmatch 'refs/heads/') { throw '回来的不是仓库清单' }
    if ([IO.File]::Exists((P 'fail.txt'))) { [IO.File]::Delete((P 'fail.txt')) }
  } catch {
    Log ('连不上仓库：' + $_.Exception.Message); $f = Lines 'fail.txt'; $now = [DateTime]::UtcNow
    if (-not $f.Count) { Add 'fail.txt' $now.ToString('s') }
    elseif ($f.Count -eq 1 -and ($now - [DateTime]::Parse($f[0])).TotalDays -ge 3) { Add 'fail.txt' '已写过'; Note @((Get-Date).ToString('yyyy-MM-dd HH:mm') + '  已经 3 天取不到新文件，多半是网络。告诉 Claude 就行。') }
    exit 1
  }
  $refs = @{}; foreach ($x in [regex]::Matches($txt, '([0-9a-f]{40}) refs/heads/pc-(\d{5})(?:\.(\d+))?(?=[\n\x00])')) {
    $k = "$([int]$x.Groups[2].Value)"; if ($x.Groups[3].Success) { $k += ".$([int]$x.Groups[3].Value)" }; $refs[$k] = $x.Groups[1].Value }
  $nums = @($refs.Keys | Where-Object { $_ -notmatch '\.' } | ForEach-Object { [int]$_ } | Sort-Object)
  # 中间缺了的号，说一声，好让人补发
  $all = @($done.Keys | ForEach-Object { [int]$_ }) + $nums | Sort-Object -Unique
  if (@($all).Count) { for ($k = @($all)[0]; $k -lt @($all)[-1]; $k++) { if ($all -notcontains $k -and -not $bad["缺 $k"]) { Add 'bad.txt' "缺 $k"; Log "第 $k 次已经不在仓库里，要补发"; Note @((Get-Date).ToString('yyyy-MM-dd HH:mm') + "  第 $k 次没有取到，请让 Claude 补发。") } } }
  foreach ($n in $nums) {
    $s = $refs["$n"]; if ($done["$n"] -or $bad["$n $s"]) { continue }
    try { Take $n $refs; Add 'done.txt' "$n"; $t = P "tmp/$n"; if ([IO.Directory]::Exists($t)) { [IO.Directory]::Delete($t, $true) } }
    catch {
      $code = 1; $e = $_.Exception.Message; Log "第 $n 次没放成：$e"
      if ($e -like 'BAD*') { Add 'bad.txt' "$n $s"; $t = P "tmp/$n"; if ([IO.Directory]::Exists($t)) { [IO.Directory]::Delete($t, $true) } }
    }
  }
  [IO.File]::WriteAllText((P 'last.txt'), (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "`r`n", $Utf8)
} catch { $code = 1; Log ('出错：' + $_.Exception.Message + ' 第 ' + $_.InvocationInfo.ScriptLineNumber + ' 行') }
finally { $lock.ReleaseMutex() }
exit $code
