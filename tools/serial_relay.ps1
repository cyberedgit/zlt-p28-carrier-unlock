<#
  serial_relay.ps1 - minimal win32 serial bridge
  Opens a COM port directly via CreateFile/SetCommState (bypasses .NET SerialPort),
  streams everything the device sends into serial.log, and sends anything you drop
  into cmd.in. Lets you drive a serial console from scripts instead of a GUI terminal.

  Usage:
    powershell -ExecutionPolicy Bypass -File serial_relay.ps1 -Port COM7 -Baud 115200
  then:
    read  -> <WorkDir>\serial.log   (append-only, shared read)
    write -> put text in <WorkDir>\cmd.in (include the trailing `n yourself)
    stop  -> write "STOP" into <WorkDir>\control
#>
param(
  [string]$Port = "COM7",
  [int]$Baud = 115200,
  [string]$WorkDir = (Join-Path $PSScriptRoot "serial")
)
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$logFile  = Join-Path $WorkDir "serial.log"
$cmdFile  = Join-Path $WorkDir "cmd.in"
$ctlFile  = Join-Path $WorkDir "control"
$statFile = Join-Path $WorkDir "status"
[IO.File]::WriteAllText($logFile, "")
[IO.File]::WriteAllText($cmdFile, "")
[IO.File]::WriteAllText($ctlFile, "")
[IO.File]::WriteAllText($statFile, "")

$sig = @'
using System;
using System.Runtime.InteropServices;
public class W32S {
  [StructLayout(LayoutKind.Sequential)]
  public struct DCB {
    public uint DCBlength; public uint BaudRate; public uint Flags;
    public ushort wReserved; public ushort XonLim; public ushort XoffLim;
    public byte ByteSize; public byte Parity; public byte StopBits;
    public sbyte XonChar; public sbyte XoffChar; public sbyte ErrorChar;
    public sbyte EofChar; public sbyte EvtChar; public ushort wReserved1;
  }
  [StructLayout(LayoutKind.Sequential)]
  public struct CTO {
    public uint ReadIntervalTimeout; public uint ReadTotalTimeoutMultiplier;
    public uint ReadTotalTimeoutConstant; public uint WriteTotalTimeoutMultiplier;
    public uint WriteTotalTimeoutConstant;
  }
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Auto)]
  public static extern IntPtr CreateFile(string n, uint a, uint s, IntPtr sec, uint c, uint f, IntPtr t);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool GetCommState(IntPtr h, ref DCB d);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetCommState(IntPtr h, ref DCB d);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetCommTimeouts(IntPtr h, ref CTO t);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetupComm(IntPtr h, uint i, uint o);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool PurgeComm(IntPtr h, uint f);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool ReadFile(IntPtr h, byte[] b, uint n, out uint r, IntPtr o);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool WriteFile(IntPtr h, byte[] b, uint n, out uint w, IntPtr o);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool CloseHandle(IntPtr h);
  public const uint GREAD = 0x80000000; public const uint GWRITE = 0x40000000; public const uint OPEN_EXISTING = 3;
}
'@
Add-Type -TypeDefinition $sig

$full = "\\.\" + $Port
$h = [W32S]::CreateFile($full, ([W32S]::GREAD -bor [W32S]::GWRITE), 0, [IntPtr]::Zero, [W32S]::OPEN_EXISTING, 0, [IntPtr]::Zero)
if ([Int64]$h -le 0) {
  $e = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
  [IO.File]::AppendAllText($statFile, "OPEN_FAIL err=$e $(Get-Date -Format o)`r`n")
  exit 1
}
[W32S]::SetupComm($h, 8192, 8192) | Out-Null
$dcb = New-Object 'W32S+DCB'
$dcb.DCBlength = [uint32][Runtime.InteropServices.Marshal]::SizeOf([type]'W32S+DCB')
[W32S]::GetCommState($h, [ref]$dcb) | Out-Null
$dcb.BaudRate = [uint32]$Baud
$dcb.ByteSize = 8
$dcb.Parity   = 0
$dcb.StopBits = 0
$dcb.Flags    = 0x0001
if (-not [W32S]::SetCommState($h, [ref]$dcb)) {
  $e = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
  [IO.File]::AppendAllText($statFile, "SetCommState_warn err=$e (continuing)`r`n")
}
$to = New-Object 'W32S+CTO'
$to.ReadIntervalTimeout = 0xFFFFFFFF
$to.ReadTotalTimeoutMultiplier = 0
$to.ReadTotalTimeoutConstant = 0
$to.WriteTotalTimeoutConstant = 2000
$to.WriteTotalTimeoutMultiplier = 10
[W32S]::SetCommTimeouts($h, [ref]$to) | Out-Null
[W32S]::PurgeComm($h, 0x000C) | Out-Null
[IO.File]::AppendAllText($statFile, "OPEN_OK pid=$PID $(Get-Date -Format o)`r`n")

$buf = New-Object byte[] 8192
try {
  while ($true) {
    $ctl = ""
    try { $ctl = [IO.File]::ReadAllText($ctlFile) } catch {}
    if ($ctl -match "STOP") { break }
    $read = [uint32]0
    $ok = [W32S]::ReadFile($h, $buf, [uint32]$buf.Length, [ref]$read, [IntPtr]::Zero)
    if ($ok -and $read -gt 0) {
      $fs = [IO.File]::Open($logFile, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
      $fs.Write($buf, 0, [int]$read); $fs.Close()
    }
    $cmd = ""
    try { $cmd = [IO.File]::ReadAllText($cmdFile) } catch {}
    if ($cmd.Length -gt 0) {
      [IO.File]::WriteAllText($cmdFile, "")
      $out = [Text.Encoding]::ASCII.GetBytes($cmd)
      $w = [uint32]0
      [W32S]::WriteFile($h, $out, [uint32]$out.Length, [ref]$w, [IntPtr]::Zero) | Out-Null
    }
    Start-Sleep -Milliseconds 80
  }
} finally {
  [W32S]::CloseHandle($h) | Out-Null
  [IO.File]::AppendAllText($statFile, "CLOSED $(Get-Date -Format o)`r`n")
}
