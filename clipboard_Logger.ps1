# Author: Jon Carracino
# Version 1.0 - 04-2026
<#
.SYNOPSIS
    Clipboard Logger with System Tray Icon
.DESCRIPTION
    Monitors clipboard changes using the Win32 AddClipboardFormatListener API
    (via inline C#) and logs text entries to clipboard_log.txt.
    A system tray icon provides Start/Stop/Exit controls.
	Note: Only logs text from clipboard. Screenshots will not export and shouldnt be in scope for this.
#>

# ── Assemblies ──────────────────────────────────────────────────────────────
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ── Inline C# Clipboard Listener ───────────────────────────────────────────
Add-Type -Language CSharp -ReferencedAssemblies System.Windows.Forms -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class ClipboardListener : NativeWindow, IDisposable
{
    private const int WM_CLIPBOARDUPDATE = 0x031D;

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AddClipboardFormatListener(IntPtr hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool RemoveClipboardFormatListener(IntPtr hwnd);

    // Flag polled by the UI timer on the main thread
    public bool HasChanged = false;

    public ClipboardListener()
    {
        var cp = new CreateParams();
        // Message-only window (HWND_MESSAGE parent)
        cp.Parent = new IntPtr(-3);
        this.CreateHandle(cp);
        AddClipboardFormatListener(this.Handle);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_CLIPBOARDUPDATE)
        {
            HasChanged = true;
        }
        base.WndProc(ref m);
    }

    public void Dispose()
    {
        RemoveClipboardFormatListener(this.Handle);
        this.DestroyHandle();
    }
}
"@

# ── Configuration ───────────────────────────────────────────────────────────
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$LogFile   = Join-Path $ScriptDir "clipboard_log.txt"
$Separator = "-" * 60

# ── State ───────────────────────────────────────────────────────────────────
$script:IsLogging  = $false
$script:EntryCount = 0
$script:LastText   = $null
$script:Listener   = $null
$script:PollTimer  = $null

# ── Create Tray Icon ───────────────────────────────────────────────────────
$TrayIcon = New-Object System.Windows.Forms.NotifyIcon
$TrayIcon.Text    = "Clipboard Logger - Stopped"
$TrayIcon.Visible = $true

# Build a simple clipboard icon programmatically
$bmp = New-Object System.Drawing.Bitmap(16, 16)
$g   = [System.Drawing.Graphics]::FromImage($bmp)
$g.Clear([System.Drawing.Color]::Transparent)
$g.FillRectangle([System.Drawing.Brushes]::SteelBlue, 2, 0, 12, 15)
$g.FillRectangle([System.Drawing.Brushes]::White, 4, 4, 8, 9)
$g.FillRectangle([System.Drawing.Brushes]::SteelBlue, 5, 0, 6, 3)
$g.Dispose()
$TrayIcon.Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())

# ── Context Menu ────────────────────────────────────────────────────────────
$ContextMenu   = New-Object System.Windows.Forms.ContextMenuStrip
$MenuToggle    = $ContextMenu.Items.Add("Start Logging")
$MenuSeparator = $ContextMenu.Items.Add("-")
$MenuOpenLog   = $ContextMenu.Items.Add("Open Log File")
$MenuOpenDir   = $ContextMenu.Items.Add("Open Log Folder")
$MenuSeparator2 = $ContextMenu.Items.Add("-")
$MenuExit      = $ContextMenu.Items.Add("Exit")

$TrayIcon.ContextMenuStrip = $ContextMenu

# ── Event Handlers ──────────────────────────────────────────────────────────
function Start-Logging {
    if ($script:IsLogging) { return }

    $script:Listener = New-Object ClipboardListener

    # Capture current clipboard so we don't re-log existing content
    try {
        $script:LastText = Get-Clipboard -Format Text -ErrorAction SilentlyContinue
    } catch {}

    # A WinForms Timer fires on the UI thread — full access to script scope
    $script:PollTimer = New-Object System.Windows.Forms.Timer
    $script:PollTimer.Interval = 200  # ms — only checks a boolean flag, very cheap
    $script:PollTimer.Add_Tick({
        if ($script:Listener -and $script:Listener.HasChanged) {
            $script:Listener.HasChanged = $false
            try {
                $text = Get-Clipboard -Format Text -ErrorAction SilentlyContinue
                if (-not [string]::IsNullOrEmpty($text) -and $text -ne $script:LastText) {
                    $script:LastText = $text
                    $script:EntryCount++
                    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                    $entry = "[$timestamp]`n$text`n$Separator`n"
                    Add-Content -Path $LogFile -Value $entry -Encoding UTF8
                    $TrayIcon.Text = "Clipboard Logger - Logging ($($script:EntryCount) entries)"
                }
            } catch {}
        }
    })
    $script:PollTimer.Start()

    $script:IsLogging   = $true
    $MenuToggle.Text    = "Stop Logging"
    $TrayIcon.Text      = "Clipboard Logger - Logging ($($script:EntryCount) entries)"
    $TrayIcon.ShowBalloonTip(1500, "Clipboard Logger", "Logging started.", [System.Windows.Forms.ToolTipIcon]::Info)
}

function Stop-Logging {
    if (-not $script:IsLogging) { return }

    if ($script:PollTimer) {
        $script:PollTimer.Stop()
        $script:PollTimer.Dispose()
        $script:PollTimer = $null
    }
    if ($script:Listener) {
        $script:Listener.Dispose()
        $script:Listener = $null
    }

    $script:IsLogging   = $false
    $MenuToggle.Text    = "Start Logging"
    $TrayIcon.Text      = "Clipboard Logger - Stopped"
    $TrayIcon.ShowBalloonTip(1500, "Clipboard Logger", "Logging stopped.", [System.Windows.Forms.ToolTipIcon]::Info)
}

function Exit-App {
    Stop-Logging
    $TrayIcon.Visible = $false
    $TrayIcon.Dispose()
    [System.Windows.Forms.Application]::Exit()
}

# ── Wire Up Menu Events ────────────────────────────────────────────────────
$MenuToggle.Add_Click({
    if ($script:IsLogging) { Stop-Logging } else { Start-Logging }
})

$MenuOpenLog.Add_Click({
    if (Test-Path $LogFile) {
        Start-Process $LogFile
    } else {
        [System.Windows.Forms.MessageBox]::Show(
            "Log file not found. Start logging and copy something first.",
            "Clipboard Logger",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        )
    }
})

$MenuOpenDir.Add_Click({
    Start-Process explorer.exe -ArgumentList $ScriptDir
})

$MenuExit.Add_Click({
    Exit-App
})

# Also allow double-click on tray icon to toggle
$TrayIcon.Add_DoubleClick({
    if ($script:IsLogging) { Stop-Logging } else { Start-Logging }
})

# ── Auto-start logging and run ─────────────────────────────────────────────
Start-Logging
[System.Windows.Forms.Application]::Run()
