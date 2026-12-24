<#
  tftp_recv.ps1 - minimal write-only TFTP server (RFC 1350 + blksize option RFC 2348)
  Receives ONE file (a TFTP WRQ / upload) and writes it to -OutFile, then exits.
  Built to pull large mtd images off an embedded device over LAN, e.g. on the device:
      tftp -p -b 1428 -l /dev/mtdblock16 <this-pc-ip>
  -p = put/upload, -b = block size. Run this first, then kick off the tftp put.

  Usage:
    powershell -ExecutionPolicy Bypass -File tftp_recv.ps1 -OutFile .\mtd16.bin
  (bind to udp/69 may need an elevated shell / firewall allow)
#>
param(
  [Parameter(Mandatory=$true)][string]$OutFile,
  [int]$Port = 69,
  [int]$OverallTimeoutSec = 900
)
$ErrorActionPreference = "Stop"
$log = "$OutFile.tftplog"
function L($m){ Add-Content -Path $log -Value ("{0} {1}" -f (Get-Date -Format o), $m) }
Set-Content -Path $log -Value "" -NoNewline
$sock = $null
try {
  $sock = New-Object System.Net.Sockets.UdpClient
  $sock.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::Socket,[Net.Sockets.SocketOptionName]::ReuseAddress,$true)
  $sock.Client.Bind((New-Object Net.IPEndPoint([Net.IPAddress]::Any,$Port)))
  $sock.Client.ReceiveTimeout = $OverallTimeoutSec * 1000
  L "listening udp/$Port -> $OutFile"
  $any = New-Object Net.IPEndPoint([Net.IPAddress]::Any,0)
  $buf = $sock.Receive([ref]$any)
  $op = $buf[0]*256 + $buf[1]
  L "pkt op=$op from $($any.Address):$($any.Port) len=$($buf.Length)"
  if($op -ne 2){ L "not WRQ abort"; return }
  $i = 2; $strs = New-Object System.Collections.Generic.List[string]
  while($i -lt $buf.Length){ $s=$i; while($i -lt $buf.Length -and $buf[$i] -ne 0){ $i++ }; $strs.Add([Text.Encoding]::ASCII.GetString($buf,$s,$i-$s)); $i++ }
  $blksize = 512; $opts = [ordered]@{}
  for($k=2; $k+1 -lt $strs.Count; $k+=2){ $opts[$strs[$k].ToLower()] = $strs[$k+1] }
  if($opts.Contains("blksize")){ $blksize = [int]$opts["blksize"] }
  L "file=$($strs[0]) mode=$($strs[1]) blksize=$blksize opts=$(($opts.Keys) -join ',')"
  $client = New-Object Net.IPEndPoint($any.Address,$any.Port)
  if($opts.Count -gt 0){
    $oack = New-Object System.Collections.Generic.List[byte]; $oack.Add(0); $oack.Add(6)
    foreach($kv in $opts.GetEnumerator()){ foreach($part in @([string]$kv.Key,[string]$kv.Value)){ $oack.AddRange([Text.Encoding]::ASCII.GetBytes($part)); $oack.Add(0) } }
    $ob = $oack.ToArray(); $sock.Send($ob,$ob.Length,$client) | Out-Null; L "sent OACK len=$($ob.Length)"
  } else { $a0=[byte[]](0,4,0,0); $sock.Send($a0,4,$client)|Out-Null; L "sent ACK0" }
  $sock.Client.ReceiveTimeout = 8000
  $fs = [IO.File]::Open($OutFile,[IO.FileMode]::Create,[IO.FileAccess]::Write)
  $expected = 1; $lastAck = $null; $done = $false; $total = 0; $retries = 0
  while(-not $done){
    try { $pkt = $sock.Receive([ref]$any) }
    catch { $retries++; if($retries -gt 30){ L "too many timeouts total=$total"; break }; if($lastAck){ $sock.Send($lastAck,$lastAck.Length,$client)|Out-Null }; continue }
    $dop = $pkt[0]*256 + $pkt[1]
    if($dop -eq 3){
      $blk = $pkt[2]*256 + $pkt[3]
      if($blk -eq $expected){
        $dlen = $pkt.Length - 4
        if($dlen -gt 0){ $fs.Write($pkt,4,$dlen); $total += $dlen }
        $ack=[byte[]](0,4,$pkt[2],$pkt[3]); $sock.Send($ack,4,$client)|Out-Null; $lastAck=$ack
        if($dlen -lt $blksize){ $done=$true; L "final blk=$blk dlen=$dlen total=$total" }
        $expected = ($expected + 1) -band 0xFFFF; $retries=0
      } elseif($blk -ne $expected){ $ack=[byte[]](0,4,$pkt[2],$pkt[3]); $sock.Send($ack,4,$client)|Out-Null }
    } elseif($dop -eq 5){ L "client ERROR $([Text.Encoding]::ASCII.GetString($pkt,4,$pkt.Length-4))"; break }
  }
  $fs.Close(); L "DONE total=$total"
} catch { L "EXC $($_.Exception.Message)" } finally { if($sock){ $sock.Close() } }
