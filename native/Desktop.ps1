$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public static class MearlWin32 {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct MouseInput { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct KeybdInput { public ushort wVk, wScan; public uint dwFlags, time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct HardwareInput { public uint uMsg; public ushort wParamL, wParamH; }
    [StructLayout(LayoutKind.Explicit)] public struct InputUnion {
        [FieldOffset(0)] public MouseInput mi;
        [FieldOffset(0)] public KeybdInput ki;
        [FieldOffset(0)] public HardwareInput hi;
    }
    [StructLayout(LayoutKind.Sequential)] public struct Input { public uint type; public InputUnion u; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct StartupInfo {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct ProcessInformation {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcess(
        string lpApplicationName,
        System.Text.StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref StartupInfo lpStartupInfo,
        out ProcessInformation lpProcessInformation);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool CloseHandle(IntPtr hObject);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalLock(IntPtr hMem);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GlobalUnlock(IntPtr hMem);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalFree(IntPtr hMem);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool EmptyClipboard();
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int nCmdShow);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr hwnd, int nIndex);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, UIntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] private static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint nInputs, Input[] pInputs, int cbSize);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    public static int StartProcessNoActivate(string path, string workingDirectory) {
        var si = new StartupInfo();
        si.cb = Marshal.SizeOf(typeof(StartupInfo));
        si.dwFlags = 1;
        si.wShowWindow = 4;
        ProcessInformation pi;
        var cmd = new System.Text.StringBuilder("\"" + path + "\"");
        if (!CreateProcess(path, cmd, IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero, workingDirectory, ref si, out pi)) {
            int error = Marshal.GetLastWin32Error();
            if (error == 740) throw new InvalidOperationException("This Windows App requires elevated privileges and cannot be launched from a standard process.");
            throw new InvalidOperationException("Windows could not start the App (Win32 error " + error + ").");
        }
        if (pi.hThread != IntPtr.Zero) CloseHandle(pi.hThread);
        if (pi.hProcess != IntPtr.Zero) CloseHandle(pi.hProcess);
        return pi.dwProcessId;
    }
    public static string GetWindowClassName(IntPtr hwnd) {
        if (hwnd == IntPtr.Zero) return "";
        var sb = new System.Text.StringBuilder(256);
        int len = GetClassName(hwnd, sb, sb.Capacity);
        return len > 0 ? sb.ToString(0, len) : "";
    }
    public static bool TrySetEditText(IntPtr hwnd, string text, bool clearFirst) {
        if (hwnd == IntPtr.Zero || !IsWindow(hwnd) || !IsWindowEnabled(hwnd)) return false;
        if ((GetWindowLong(hwnd, -16) & 0x0800) != 0) return false;
        string cls = GetWindowClassName(hwnd).ToLowerInvariant();
        if (cls != "edit" && cls != "richedit" && cls != "richedit20a" && cls != "richedit20w" &&
            cls != "richedit50w" && cls != "richeditd2dpt") return false;
        if (!clearFirst && text.Length == 0) return true;
        string normalized = text.Replace("\r\n", "\n").Replace("\r", "\n").Replace("\n", "\r\n");
        UIntPtr result;
        if (clearFirst) {
            if (SendMessageTimeout(hwnd, 0x00B1, UIntPtr.Zero, (IntPtr)(-1), 2, 2000, out result) == IntPtr.Zero) return false;
        } else {
            if (SendMessageTimeout(hwnd, 0x000E, UIntPtr.Zero, IntPtr.Zero, 2, 2000, out result) == IntPtr.Zero) return false;
            ulong rawLen = result.ToUInt64();
            if (rawLen > (ulong)int.MaxValue) return false;
            int length = (int)rawLen;
            if (SendMessageTimeout(hwnd, 0x00B1, (UIntPtr)(uint)length, (IntPtr)length, 2, 2000, out result) == IntPtr.Zero) return false;
        }
        if (SendMessageTimeout(hwnd, 0x00C2, (UIntPtr)1, normalized, 2, 2000, out result) == IntPtr.Zero) return false;
        return true;
    }
    public static bool ContainsPoint(IntPtr window, int x, int y) {
        var hit = WindowFromPoint(new Point { X = x, Y = y });
        return hit == window || GetAncestor(hit, 2) == window;
    }
    public static bool Hover(IntPtr window, int x, int y) {
        if (GetForegroundWindow() != window || !ContainsPoint(window, x, y)) return false;
        return SetCursorPos(x, y);
    }
    public static bool Click(IntPtr window, int x, int y, string button, int clickCount, byte[] modifiers) {
        if (GetForegroundWindow() != window || !ContainsPoint(window, x, y)) return false;
        uint downFlag = 2, upFlag = 4;
        int checkKey = 1;
        if (button == "right") { downFlag = 8; upFlag = 16; checkKey = 2; }
        else if (button == "middle") { downFlag = 32; upFlag = 64; checkKey = 4; }
        if (GetAsyncKeyState(checkKey) < 0) return false;
        if (!SetCursorPos(x, y)) return false;
        foreach (byte modifier in modifiers) keybd_event(modifier, 0, 0, UIntPtr.Zero);
        try {
            int count = Math.Max(1, clickCount);
            for (int i = 0; i < count; i++) {
                mouse_event(downFlag, 0, 0, 0, UIntPtr.Zero);
                mouse_event(upFlag, 0, 0, 0, UIntPtr.Zero);
                if (i + 1 < count) Thread.Sleep(40);
            }
        } finally {
            for (int i = modifiers.Length - 1; i >= 0; i--) keybd_event(modifiers[i], 0, 2, UIntPtr.Zero);
        }
        return true;
    }
    public static bool Drag(IntPtr window, int x, int y, int endX, int endY, int duration) {
        if (GetForegroundWindow() != window || !ContainsPoint(window, x, y) ||
            !ContainsPoint(window, endX, endY) || (GetAsyncKeyState(1) < 0)) return false;
        if (!SetCursorPos(x, y)) return false;
        mouse_event(2, 0, 0, 0, UIntPtr.Zero);
        try {
            if (duration > 0) {
                int steps = Math.Max(1, duration / 16);
                for (int i = 1; i <= steps; i++) {
                    Thread.Sleep(Math.Max(1, duration / steps));
                    if (GetForegroundWindow() != window) throw new InvalidOperationException("Target lost focus during the drag.");
                    var nextX = x + (endX - x) * i / steps;
                    var nextY = y + (endY - y) * i / steps;
                    if (!ContainsPoint(window, nextX, nextY))
                        throw new InvalidOperationException("The drag path became obstructed.");
                    SetCursorPos(nextX, nextY);
                }
            }
        } finally { mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
        return true;
    }
    private static bool CanSendKeys(IntPtr window) {
        return GetForegroundWindow() == window && GetAsyncKeyState(16) >= 0 && GetAsyncKeyState(17) >= 0 &&
            GetAsyncKeyState(18) >= 0 && GetAsyncKeyState(91) >= 0 && GetAsyncKeyState(92) >= 0;
    }
    public static bool Press(IntPtr window, byte key, byte[] modifiers) {
        if (!CanSendKeys(window)) return false;
        foreach (byte modifier in modifiers) keybd_event(modifier, 0, 0, UIntPtr.Zero);
        try {
            keybd_event(key, 0, 0, UIntPtr.Zero);
            keybd_event(key, 0, 2, UIntPtr.Zero);
        } finally {
            for (int i = modifiers.Length - 1; i >= 0; i--) keybd_event(modifiers[i], 0, 2, UIntPtr.Zero);
        }
        return true;
    }
    public static bool TypeText(IntPtr window, string text) {
        if (!CanSendKeys(window)) return false;
        if (string.IsNullOrEmpty(text)) return true;
        int cbSize = Marshal.SizeOf(typeof(Input));
        var batch = new System.Collections.Generic.List<Input>(128);
        for (int i = 0; i < text.Length; i++) {
            char ch = text[i];
            if (ch == '\r') {
                if (i + 1 < text.Length && text[i + 1] == '\n') i++;
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x0D } } });
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x0D, dwFlags = 2 } } });
            } else if (ch == '\n') {
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x0D } } });
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x0D, dwFlags = 2 } } });
            } else if (ch == '\t') {
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x09 } } });
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wVk = 0x09, dwFlags = 2 } } });
            } else {
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wScan = (ushort)ch, dwFlags = 4 } } });
                batch.Add(new Input { type = 1, u = new InputUnion { ki = new KeybdInput { wScan = (ushort)ch, dwFlags = 6 } } });
            }
            if (batch.Count >= 32 || i == text.Length - 1) {
                if (!CanSendKeys(window)) return false;
                var arr = batch.ToArray();
                if (SendInput((uint)arr.Length, arr, cbSize) != arr.Length) return false;
                batch.Clear();
                if (i < text.Length - 1) Thread.Sleep(5);
            }
        }
        return true;
    }
    public static bool SetClipboardFiles(string[] paths) {
        if (paths == null || paths.Length == 0) return false;
        var builder = new System.Text.StringBuilder();
        foreach (string path in paths) {
            builder.Append(path);
            builder.Append('\0');
        }
        builder.Append('\0');
        byte[] pathBytes = System.Text.Encoding.Unicode.GetBytes(builder.ToString());
        byte[] buffer = new byte[20 + pathBytes.Length];
        // DROPFILES header: pFiles = 20, pt = (0, 0), fNC = 0, fWide = 1
        buffer[0] = 20;
        buffer[16] = 1;
        Buffer.BlockCopy(pathBytes, 0, buffer, 20, pathBytes.Length);
        IntPtr hGlobal = GlobalAlloc(0x0042, (UIntPtr)buffer.Length);
        if (hGlobal == IntPtr.Zero) return false;
        IntPtr ptr = GlobalLock(hGlobal);
        if (ptr == IntPtr.Zero) {
            GlobalFree(hGlobal);
            return false;
        }
        try {
            Marshal.Copy(buffer, 0, ptr, buffer.Length);
        } finally {
            GlobalUnlock(hGlobal);
        }
        bool opened = false;
        for (int i = 0; i < 6; i++) {
            if (OpenClipboard(IntPtr.Zero)) { opened = true; break; }
            Thread.Sleep(20);
        }
        if (!opened) {
            GlobalFree(hGlobal);
            return false;
        }
        try {
            if (!EmptyClipboard()) {
                GlobalFree(hGlobal);
                return false;
            }
            if (SetClipboardData(15, hGlobal) == IntPtr.Zero) {
                GlobalFree(hGlobal);
                return false;
            }
            return true;
        } finally {
            CloseClipboard();
        }
    }
}
'@
[void][MearlWin32]::SetProcessDPIAware()

$script:attached = @{}
$script:nextTab = 0
$script:nextRef = 0
$script:walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker

function Fail([string]$message) {
    $exception = [InvalidOperationException]::new($message)
    $exception.Data['precondition'] = $true
    throw $exception
}

function Get-TargetProcess($target) {
    $process = Get-Process -Id $target.processId -ErrorAction SilentlyContinue
    if ($process -and $process.StartTime.ToUniversalTime().Ticks.ToString() -eq $target.started) { return $process }
}

function Get-Application($params) {
    $target = $script:attached[[int]$params.pid]
    if (!$target -or $target.started -ne $params.started -or !$params.appId -or $target.appId -ne $params.appId -or
        !(Get-TargetProcess $target)) { Fail 'This Windows App has exited. Reconnect it.' }
    return $target
}

function Open-App($params) {
    $appId = [string]$params.appId
    if ([string]::IsNullOrWhiteSpace($appId)) { Fail 'Supply an executable name or absolute path.' }
    $absolute = [IO.Path]::IsPathRooted($appId)
    if ($absolute -and $appId -notmatch '^[A-Za-z]:[\\/]') { Fail 'Use a local absolute executable path.' }
    if (!$absolute -and $appId -notmatch '^[\p{L}\p{N}_. -]+$') { Fail 'Supply an executable name or local absolute path.' }
    $path = if ($absolute) { [IO.Path]::GetFullPath($appId) } else { $null }
    $name = [IO.Path]::GetFileName($appId)
    if ($name.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $running = @(Get-Process -Name ([System.Management.Automation.WildcardPattern]::Escape($name)) -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -eq $sessionId -and $_.MainWindowHandle -ne 0 -and (!$path -or $_.Path -eq $path) })
    if ($running.Count -gt 1) { Fail 'Multiple Windows processes match this appId. Use its absolute path to narrow the match.' }
    $owned = $false
    if ($running.Count) {
        $process = $running[0]
        if ($params.background -eq $false) {
            if ([MearlWin32]::IsIconic($process.MainWindowHandle)) { [void][MearlWin32]::ShowWindow($process.MainWindowHandle, 9) }
            [void][MearlWin32]::SetForegroundWindow($process.MainWindowHandle)
        }
    }
    else {
        if ($params.operation -eq 'attach') { Fail 'No running Windows App with a window matches this appId.' }
        if (!$path) {
            $command = Get-Command -Name "$name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($command) { $path = $command.Source }
        }
        if (!$path -or ![IO.File]::Exists($path) -or [IO.Path]::GetExtension($path) -ne '.exe') {
            Fail 'No executable matched. Supply the absolute path to the installed .exe.'
        }
        if ($params.background -ne $false) {
            try {
                $newPid = [MearlWin32]::StartProcessNoActivate($path, ([IO.Path]::GetDirectoryName($path)))
            } catch {
                $msg = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
                Fail $msg
            }
            $process = Get-Process -Id $newPid -ErrorAction SilentlyContinue
            if (!$process) { Fail 'The Windows App exited immediately after launch.' }
        } else {
            $process = Start-Process -FilePath $path -WorkingDirectory ([IO.Path]::GetDirectoryName($path)) -WindowStyle 'Normal' -PassThru
        }
        $owned = $true
    }
    $started = $process.StartTime.ToUniversalTime().Ticks.ToString()
    $current = $script:attached[$process.Id]
    if ($current -and $current.started -eq $started) { return $current.app }
    $app = @{ appId = $appId; pid = $process.Id; started = $started; title = $name; owned = $owned; screenshot = $true }
    $script:attached[$process.Id] = @{
        processId = $process.Id; started = $started; appId = $appId; windows = @{}; app = $app
    }
    return $app
}

function Get-AppOptions {
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $known = @{}
    foreach ($process in @(Get-Process | Where-Object { $_.SessionId -eq $sessionId -and $_.MainWindowHandle -ne 0 })) {
        if ($process.Path -and !$known.ContainsKey($process.Path)) {
            $known[$process.Path] = @{ value = $process.Path; label = $process.ProcessName }
        }
    }
    return ,@($known.Values | Sort-Object { $_.label })
}

function Get-Windows($target) {
    $predicate = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $target.processId)
    $items = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
        [System.Windows.Automation.TreeScope]::Children, $predicate)
    $current = @{}
    foreach ($element in $items) {
        $info = $element.Current
        if ($info.NativeWindowHandle -eq 0 -or $info.ControlType -notin
            @([System.Windows.Automation.ControlType]::Window, [System.Windows.Automation.ControlType]::Pane)) { continue }
        $key = $info.NativeWindowHandle.ToString() + ':' + ($element.GetRuntimeId() -join '/')
        $known = $target.windows[$key]
        if ($null -eq $known) {
            $script:nextTab++
            $known = @{ id = $script:nextTab; refs = @{}; ocrRefs = @{}; capture = $null; element = $element; hwnd = [IntPtr]$info.NativeWindowHandle }
        }
        $known.element = $element
        $current[$key] = $known
    }
    $target.windows = $current
    return ,@($current.Values | Sort-Object { $_.id })
}

function Get-Window($target, $tab) {
    foreach ($window in (Get-Windows $target)) {
        if ($window.id -eq $tab) { return $window }
    }
    Fail 'This Windows window is no longer available. Run tab_list again.'
}

function Get-Pattern($element, $pattern) {
    $value = $null
    if ($element.TryGetCurrentPattern($pattern, [ref]$value)) { return $value }
}

function Get-ControlText($element) {
    $value = Get-Pattern $element ([System.Windows.Automation.ValuePattern]::Pattern)
    if ($value -and $value.Current.Value) { return [string]$value.Current.Value }
    $textPattern = Get-Pattern $element ([System.Windows.Automation.TextPattern]::Pattern)
    if ($textPattern) {
        try {
            $range = $textPattern.DocumentRange
            if ($range) { return [string]$range.GetText(1000) }
        } catch {}
    }
    return $null
}

function Normalize-LineEndings([string]$value) {
    if ($null -eq $value) { return '' }
    return $value.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Set-ControlText($element, $params, $window) {
    if (!$element.Current.IsEnabled) { Fail 'The Windows control is disabled.' }
    $text = [string]$params.text
    $value = Get-Pattern $element ([System.Windows.Automation.ValuePattern]::Pattern)
    if ($value -and !$value.Current.IsReadOnly) {
        if ($element.Current.IsPassword -and !$params.clearFirst) { Fail 'Use clearFirst to replace a password field.' }
        $value.SetValue($(if ($params.clearFirst) { $text } else { $value.Current.Value + $text }))
        return @{ typed = $true; textLength = $text.Length; dispatchMode = 'uia' }
    }
    $textPattern = Get-Pattern $element ([System.Windows.Automation.TextPattern]::Pattern)
    $controlType = $element.Current.ControlType
    $editableType = ($controlType -eq [System.Windows.Automation.ControlType]::Document) -or ($controlType -eq [System.Windows.Automation.ControlType]::Edit)
    if (!$textPattern -and !$editableType) { Fail 'The Windows control has no writable value.' }
    if ($textPattern) {
        try {
            $ro = $textPattern.DocumentRange.GetAttributeValue([System.Windows.Automation.TextPattern]::IsReadOnlyAttribute)
            if ($ro -is [bool] -and $ro) { Fail 'The Windows control is read-only.' }
        } catch {}
    }
    if ($element.Current.IsPassword -and !$params.clearFirst) { Fail 'Use clearFirst to replace a password field.' }
    $controlHwnd = [IntPtr]$element.Current.NativeWindowHandle
    if ($textPattern -and !$element.Current.IsPassword -and $controlHwnd -ne [IntPtr]::Zero -and $controlHwnd -ne $window.hwnd -and (Owns-Handle $controlHwnd $window)) {
        $beforeNorm = Normalize-LineEndings (Get-ControlText $element)
        $textNorm = Normalize-LineEndings $text
        $canVerify = ($params.clearFirst -and $textNorm.Length -le 900) -or (!$params.clearFirst -and ($beforeNorm.Length + $textNorm.Length -le 900))
        if ($canVerify -and [MearlWin32]::TrySetEditText($controlHwnd, $text, [bool]$params.clearFirst)) {
            $changed = $false
            $noOp = (!$params.clearFirst -and $textNorm.Length -eq 0) -or ($params.clearFirst -and $textNorm.Length -eq 0 -and $beforeNorm.Length -eq 0)
            if ($noOp) {
                $changed = $true
            } else {
                for ($i = 0; $i -lt 10; $i++) {
                    $afterNorm = Normalize-LineEndings (Get-ControlText $element)
                    if ($afterNorm -cne $beforeNorm -or ($params.clearFirst -and ($afterNorm -ceq $textNorm -or $afterNorm -ceq ($textNorm + "`n")))) {
                        $changed = $true
                        break
                    }
                    Start-Sleep -Milliseconds 15
                }
            }
            if ($changed) {
                return @{ typed = $true; textLength = $text.Length; dispatchMode = 'win32' }
            }
        }
    }
    if ([MearlWin32]::IsIconic($window.hwnd)) {
        Fail 'The Windows window is minimized. Restore it before typing into this control.'
    }
    $previousForeground = [MearlWin32]::GetForegroundWindow()
    $stoleFocus = $false
    if ($previousForeground -ne $window.hwnd) {
        [void][MearlWin32]::SetForegroundWindow($window.hwnd)
        for ($i = 0; $i -lt 10 -and [MearlWin32]::GetForegroundWindow() -ne $window.hwnd; $i++) { Start-Sleep -Milliseconds 15 }
        if ([MearlWin32]::GetForegroundWindow() -eq $window.hwnd) { $stoleFocus = $true }
    }
    if ([MearlWin32]::GetForegroundWindow() -ne $window.hwnd) {
        Fail 'Typing into this Windows control requires the target window in the foreground.'
    }
    try {
        try { $element.SetFocus() } catch {}
        Start-Sleep -Milliseconds 30
        if ($params.clearFirst) {
            if (![MearlWin32]::Press($window.hwnd, 65, [byte[]]@(17))) {
                Fail 'Typing into this Windows control requires the target window in the foreground and no physical modifier keys held.'
            }
            Start-Sleep -Milliseconds 20
            if (![MearlWin32]::Press($window.hwnd, 8, [byte[]]@())) {
                Fail 'Typing into this Windows control requires the target window in the foreground and no physical modifier keys held.'
            }
            Start-Sleep -Milliseconds 20
        } elseif ($text.Length -gt 0) {
            [void][MearlWin32]::Press($window.hwnd, 35, [byte[]]@(17))
            Start-Sleep -Milliseconds 20
        }
        if ($text.Length -gt 0 -and ![MearlWin32]::TypeText($window.hwnd, $text)) {
            Fail 'Typing into this Windows control requires the target window in the foreground and no physical modifier keys held.'
        }
        if ($text.Length -gt 0 -and !$element.Current.IsPassword) {
            $prevLen = -1
            $stable = 0
            for ($i = 0; $i -lt 30; $i++) {
                Start-Sleep -Milliseconds 35
                $cur = Get-ControlText $element
                $curLen = if ($cur) { $cur.Length } else { 0 }
                if ($curLen -eq $prevLen -and $curLen -gt 0) {
                    $stable++
                    if ($stable -ge 2) { break }
                } else {
                    $prevLen = $curLen
                    $stable = 0
                }
            }
        }
    } finally {
        if ($stoleFocus -and $previousForeground -ne [IntPtr]::Zero -and
            [MearlWin32]::IsWindow($previousForeground) -and
            [MearlWin32]::GetForegroundWindow() -eq $window.hwnd) {
            [void][MearlWin32]::SetForegroundWindow($previousForeground)
        }
    }
    return @{ typed = $true; textLength = $text.Length; dispatchMode = 'keyboard' }
}

function Owns-Handle([IntPtr]$handle, $window) {
    return $handle -eq [IntPtr]::Zero -or $handle -eq $window.hwnd -or
        [MearlWin32]::GetAncestor($handle, 2) -eq $window.hwnd -or
        [MearlWin32]::GetAncestor($handle, 3) -eq $window.hwnd
}

function Read-Node($element, $window, $state, [int]$depth) {
    if ($depth -gt $state.depth -or $state.count -ge $state.max) { $state.truncated = $true; return }
    $info = $element.Current
    if ($info.NativeWindowHandle -ne 0 -and !(Owns-Handle ([IntPtr]$info.NativeWindowHandle) $window)) { return }
    $state.count++
    $script:nextRef++
    $ref = '@e' + $script:nextRef
    $window.refs[$ref] = $element
    $name = $info.Name
    $role = $info.ControlType.ProgrammaticName.Split('.')[-1].ToLowerInvariant()
    if ($role -eq 'edit') { $role = 'textbox' }
    if ($name.Length -gt 1000) { $name = $name.Substring(0, 1000) }
    $node = @{ ref = $ref; role = $role; name = [string]$name; disabled = !$info.IsEnabled; focused = $info.HasKeyboardFocus }
    $hasText = ![string]::IsNullOrWhiteSpace([string]$name)
    if (!$info.IsPassword) {
        $raw = Get-ControlText $element
        if ($raw) {
            $node.value = $raw.Substring(0, [Math]::Min($raw.Length, 1000))
            if (![string]::IsNullOrWhiteSpace([string]$raw)) { $hasText = $true }
        }
    }
    $bounds = $info.BoundingRectangle
    if ($depth -gt 1 -and !$info.IsOffscreen -and !$bounds.IsEmpty -and $bounds.Width -gt 0 -and $bounds.Height -gt 0) {
        if ($hasText) {
            $state.axTextCount++
            if ($state.windowWidth -gt 0 -and ($bounds.Width -lt ($state.windowWidth * 0.85) -or $bounds.Height -lt ($state.windowHeight * 0.35))) {
                $state.axTextRects.Add($bounds)
            }
        }
    }
    $children = [Collections.Generic.List[object]]::new()
    for ($child = $script:walker.GetFirstChild($element); $child; $child = $script:walker.GetNextSibling($child)) {
        try {
            $nodeChild = Read-Node $child $window $state ($depth + 1)
            if ($nodeChild) { $children.Add($nodeChild) }
        } catch [System.Windows.Automation.ElementNotAvailableException] {}
        if ($state.truncated) { break }
    }
    if ($depth -gt 1 -and $children.Count -eq 0 -and !$info.IsOffscreen -and !$bounds.IsEmpty -and $state.windowArea -gt 10000 -and
        (($bounds.Width * $bounds.Height) / $state.windowArea) -ge 0.35 -and $role -in @('pane', 'custom', 'group', 'document', 'image')) {
        $state.hasLargeOpaque = $true
    }
    if ($children.Count) { $node.children = $children.ToArray() }
    return $node
}

function Within-Window($element, $window) {
    try {
        for ($count = 0; $element -and $count -lt 96; $count++) {
            if ($element.Equals($window.element)) { return $true }
            $handle = $element.Current.NativeWindowHandle
            if ($handle -ne 0 -and !(Owns-Handle ([IntPtr]$handle) $window)) { return $false }
            $element = $script:walker.GetParent($element)
        }
    } catch [System.Windows.Automation.ElementNotAvailableException] {}
    return $false
}

function Get-Reference($window, $ref) {
    $element = $window.refs[[string]$ref]
    if (!$element -or !(Within-Window $element $window)) { Fail 'This Windows control changed. Take a fresh snapshot.' }
    return $element
}

function Get-ControlAction($element) {
    if (!$element.Current.IsEnabled) { return }
    foreach ($patternId in @(
        [System.Windows.Automation.InvokePattern]::Pattern,
        [System.Windows.Automation.SelectionItemPattern]::Pattern,
        [System.Windows.Automation.TogglePattern]::Pattern,
        [System.Windows.Automation.ExpandCollapsePattern]::Pattern
    )) {
        $pattern = Get-Pattern $element $patternId
        if ($pattern -is [System.Windows.Automation.ExpandCollapsePattern] -and
            $pattern.Current.ExpandCollapseState -eq [System.Windows.Automation.ExpandCollapseState]::LeafNode) { continue }
        if ($pattern) { return $pattern }
    }
}

function Invoke-Control($pattern) {
    if (!$pattern) { Fail 'This Windows control does not expose an enabled invoke, selection, toggle or expand action.' }
    if ($pattern -is [System.Windows.Automation.InvokePattern]) { $pattern.Invoke(); return }
    if ($pattern -is [System.Windows.Automation.SelectionItemPattern]) { $pattern.Select(); return }
    if ($pattern -is [System.Windows.Automation.TogglePattern]) { $pattern.Toggle(); return }
    if ($pattern -is [System.Windows.Automation.ExpandCollapsePattern]) {
        if ($pattern.Current.ExpandCollapseState -eq [System.Windows.Automation.ExpandCollapseState]::Expanded) { $pattern.Collapse() }
        else { $pattern.Expand() }
    }
}

function Get-PointAction($point, $window) {
    $element = $window.element
    $action = $null
    $location = [System.Windows.Point]::new($point.x, $point.y)
    for ($count = 0; $count -lt 64 -and $element; $count++) {
        $candidate = Get-ControlAction $element
        if ($candidate) { $action = $candidate }
        $match = $null
        for ($child = $script:walker.GetFirstChild($element); $child; $child = $script:walker.GetNextSibling($child)) {
            $info = $child.Current
            if ($info.IsOffscreen -or !$info.BoundingRectangle.Contains($location) -or !(Within-Window $child $window)) { continue }
            if ($match) { return }
            $match = $child
        }
        $element = $match
    }
    return $action
}

function Get-Bounds($window) {
    if ([MearlWin32]::IsIconic($window.hwnd)) {
        Fail 'The Windows window is minimized. Restore it before capturing or using coordinates.'
    }
    $rect = [MearlWin32+Rect]::new()
    if (![MearlWin32]::GetWindowRect($window.hwnd, [ref]$rect) -or $rect.Right -le $rect.Left -or $rect.Bottom -le $rect.Top) {
        Fail 'This Windows window has no capture bounds.'
    }
    return $rect
}

function Get-Point($inputPoint, $window) {
    if ($inputPoint -is [string]) {
        $ocr = $window.ocrRefs[[string]$inputPoint]
        if ($ocr) {
            $rect = Get-Bounds $window
            if ("$($rect.Left),$($rect.Top),$($rect.Right),$($rect.Bottom)" -ne $ocr.key) {
                $window.ocrRefs.Clear()
                Fail 'The Windows window moved or resized since the OCR snapshot. Run page_snapshot again.'
            }
            return @{ x = [int]$ocr.x; y = [int]$ocr.y }
        }
        $info = (Get-Reference $window $inputPoint).Current
        if ($info.IsOffscreen -or $info.BoundingRectangle.IsEmpty) { Fail 'The referenced Windows control is offscreen.' }
        $rect = $info.BoundingRectangle
        return @{ x = [int]($rect.Left + $rect.Width / 2); y = [int]($rect.Top + $rect.Height / 2) }
    }
    $rect = Get-Bounds $window
    $capture = $window.capture
    if (!$capture -or "$($rect.Left),$($rect.Top),$($rect.Right),$($rect.Bottom)" -ne $capture.key -or
        $null -eq $inputPoint.x -or $null -eq $inputPoint.y -or $inputPoint.x -lt 0 -or $inputPoint.y -lt 0 -or
        $inputPoint.x -ge ($rect.Right - $rect.Left) -or $inputPoint.y -ge ($rect.Bottom - $rect.Top)) {
        Fail 'Take a fresh page_screenshot and supply points within the unchanged Windows window.'
    }
    return @{ x = [int]($rect.Left + [Math]::Floor($inputPoint.x)); y = [int]($rect.Top + [Math]::Floor($inputPoint.y)) }
}

function Invoke-WindowOcr($window, $state) {
    $nodes = [Collections.Generic.List[object]]::new()
    try {
        $rect = Get-Bounds $window
        $width = $rect.Right - $rect.Left
        $height = $rect.Bottom - $rect.Top
        if ($width -lt 20 -or $height -lt 20 -or $width -gt 8192 -or $height -gt 8192 -or ([long]$width * $height) -gt 20000000) {
            return @{ nodes = @(); warning = $null }
        }
        $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Storage.Streams.DataWriter, Windows.Foundation, ContentType = WindowsRuntime]
        $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
        if (!$engine) { return @{ nodes = @(); warning = 'Windows OCR engine is unavailable for current profile languages.' } }
        $bitmap = [Drawing.Bitmap]::new($width, $height)
        $stream = [IO.MemoryStream]::new()
        try {
            $graphics = [Drawing.Graphics]::FromImage($bitmap)
            try {
                $dc = $graphics.GetHdc()
                try {
                    if (![MearlWin32]::PrintWindow($window.hwnd, $dc, 2) -and ![MearlWin32]::PrintWindow($window.hwnd, $dc, 0)) {
                        return @{ nodes = @(); warning = 'The Windows App declined window capture for OCR.' }
                    }
                } finally { $graphics.ReleaseHdc($dc) }
            } finally { $graphics.Dispose() }
            $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
            $bytes = $stream.ToArray()
        } finally { $stream.Dispose(); $bitmap.Dispose() }

        $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]
        function Await-WinRT($op, $resultType) {
            $task = $asTaskGeneric.MakeGenericMethod($resultType).Invoke($null, @($op))
            $task.Wait() | Out-Null
            return $task.Result
        }
        $ras = [Windows.Storage.Streams.InMemoryRandomAccessStream]::new()
        $writer = [Windows.Storage.Streams.DataWriter]::new($ras)
        $writer.WriteBytes($bytes)
        $writer.StoreAsync().GetResults() | Out-Null
        $ras.Seek(0)
        $decoder = Await-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $softBitmap = Await-WinRT ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $ocrResult = Await-WinRT ($engine.RecognizeAsync($softBitmap)) ([Windows.Media.Ocr.OcrResult])
        $boundsKey = "$($rect.Left),$($rect.Top),$($rect.Right),$($rect.Bottom)"
        foreach ($line in $ocrResult.Lines) {
            if ($state.count -ge $state.max) { $state.truncated = $true; break }
            $text = [string]$line.Text
            if ([string]::IsNullOrWhiteSpace($text)) { continue }
            $minX = [double]::PositiveInfinity; $minY = [double]::PositiveInfinity
            $maxX = 0.0; $maxY = 0.0
            foreach ($word in $line.Words) {
                $r = $word.BoundingRect
                if ($r.X -lt $minX) { $minX = $r.X }
                if ($r.Y -lt $minY) { $minY = $r.Y }
                if (($r.X + $r.Width) -gt $maxX) { $maxX = $r.X + $r.Width }
                if (($r.Y + $r.Height) -gt $maxY) { $maxY = $r.Y + $r.Height }
            }
            if ([double]::IsInfinity($minX)) { continue }
            $cx = [int]($rect.Left + ($minX + $maxX) / 2.0)
            $cy = [int]($rect.Top + ($minY + $maxY) / 2.0)
            $pt = [System.Windows.Point]::new($cx, $cy)
            $covered = $false
            foreach ($existing in $state.axTextRects) {
                if ($existing.Contains($pt)) { $covered = $true; break }
            }
            if ($covered) { continue }
            $state.count++
            $script:nextRef++
            $ref = '@e' + $script:nextRef
            $trimmed = $text.Trim()
            if ($trimmed.Length -gt 1000) { $trimmed = $trimmed.Substring(0, 1000) }
            $window.ocrRefs[$ref] = @{ key = $boundsKey; x = $cx; y = $cy; text = $trimmed }
            $nodes.Add(@{ ref = $ref; role = 'ocr_text'; name = $trimmed })
        }
        return @{ nodes = $nodes.ToArray(); warning = $null }
    } catch {
        return @{ nodes = @(); warning = "OCR fallback failed: $($_.Exception.Message)" }
    }
}

function Read-Screenshot($window) {
    $rect = Get-Bounds $window
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    if ($width -gt 8192 -or $height -gt 8192 -or ([long]$width * $height) -gt 20000000) { Fail 'The Windows window is too large to capture.' }
    $bitmap = [Drawing.Bitmap]::new($width, $height)
    $stream = [IO.MemoryStream]::new()
    try {
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $dc = $graphics.GetHdc()
            try {
                if (![MearlWin32]::PrintWindow($window.hwnd, $dc, 2) -and ![MearlWin32]::PrintWindow($window.hwnd, $dc, 0)) {
                    Fail 'The Windows App declined window capture.'
                }
            } finally { $graphics.ReleaseHdc($dc) }
        } finally { $graphics.Dispose() }
        $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
        $bytes = $stream.ToArray()
        $window.capture = @{ key = "$($rect.Left),$($rect.Top),$($rect.Right),$($rect.Bottom)" }
        return @{ meta = @{ format = 'png'; width = $width; height = $height; size = $bytes.Length; title = $window.element.Current.Name }
            data = [Convert]::ToBase64String($bytes) }
    } finally { $stream.Dispose(); $bitmap.Dispose() }
}

function Scroll-Window($params, $window) {
    $id = [System.Windows.Automation.ScrollPattern]::Pattern
    $horizontal = $params.direction -in @('left', 'right')
    $element = $window.element
    if ($params.ref) { $element = Get-Reference $window $params.ref }
    $pattern = Get-Pattern $element $id
    if (!$params.ref -and !$pattern) {
        $predicate = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::IsScrollPatternAvailableProperty, $true)
        $eligible = @(foreach ($candidate in $element.FindAll([System.Windows.Automation.TreeScope]::Descendants, $predicate)) {
            $scroll = Get-Pattern $candidate $id
            $canScroll = if ($horizontal) { $scroll -and $scroll.Current.HorizontallyScrollable } else { $scroll -and $scroll.Current.VerticallyScrollable }
            if ($canScroll -and (Within-Window $candidate $window)) { $scroll }
        })
        if ($eligible.Count -gt 1) { Fail 'Multiple scroll areas are available. Use @eN to select one.' }
        if ($eligible.Count -eq 1) { $pattern = $eligible[0] }
    } elseif ($params.ref -and $params.containerPolicy -ne 'self') {
        while ($element -and (!$pattern -or -not $(if ($horizontal) { $pattern.Current.HorizontallyScrollable } else { $pattern.Current.VerticallyScrollable }))) {
            if ($element.Equals($window.element)) { break }
            $element = $script:walker.GetParent($element)
            if ($element) { $pattern = Get-Pattern $element $id }
        }
    }
    if ($horizontal) {
        if (!$pattern -or !$pattern.Current.HorizontallyScrollable) { Fail 'No horizontal UI Automation scrolling is available for this target.' }
        $current = $pattern.Current.HorizontalScrollPercent
        if ($current -ge 0) {
            $step = [Math]::Min(100, 15 * [double]$params.distance / 400)
            $next = if ($params.direction -eq 'left') { [Math]::Max(0, $current - $step) } else { [Math]::Min(100, $current + $step) }
            if ($next -eq $current) { return @{ scrolled = $false; direction = $params.direction } }
            try {
                $pattern.SetScrollPercent($next, [System.Windows.Automation.ScrollPattern]::NoScroll)
                return @{ scrolled = $true; direction = $params.direction }
            } catch {}
        }
        $amount = if ($params.direction -eq 'left') {
            if ([double]$params.distance -ge 400) { [System.Windows.Automation.ScrollAmount]::LargeDecrement }
            else { [System.Windows.Automation.ScrollAmount]::SmallDecrement }
        } else {
            if ([double]$params.distance -ge 400) { [System.Windows.Automation.ScrollAmount]::LargeIncrement }
            else { [System.Windows.Automation.ScrollAmount]::SmallIncrement }
        }
        $pattern.Scroll($amount, [System.Windows.Automation.ScrollAmount]::NoAmount)
        return @{ scrolled = $true; direction = $params.direction }
    }
    if (!$pattern -or !$pattern.Current.VerticallyScrollable) { Fail 'No vertical UI Automation scrolling is available for this target.' }
    $current = $pattern.Current.VerticalScrollPercent
    if ($current -ge 0) {
        $step = [Math]::Min(100, 15 * [double]$params.distance / 400)
        $next = switch ($params.direction) {
            'top' { 0 }
            'bottom' { 100 }
            'up' { [Math]::Max(0, $current - $step) }
            'down' { [Math]::Min(100, $current + $step) }
        }
        if ($next -eq $current) { return @{ scrolled = $false; direction = $params.direction } }
        try {
            $pattern.SetScrollPercent([System.Windows.Automation.ScrollPattern]::NoScroll, $next)
            return @{ scrolled = $true; direction = $params.direction }
        } catch {}
    }
    if ($params.direction -notin @('up', 'down')) {
        Fail 'This Windows scroll area does not support percentage-based top or bottom scrolling.'
    }
    $amount = if ($params.direction -eq 'up') {
        if ([double]$params.distance -ge 400) { [System.Windows.Automation.ScrollAmount]::LargeDecrement }
        else { [System.Windows.Automation.ScrollAmount]::SmallDecrement }
    } else {
        if ([double]$params.distance -ge 400) { [System.Windows.Automation.ScrollAmount]::LargeIncrement }
        else { [System.Windows.Automation.ScrollAmount]::SmallIncrement }
    }
    $pattern.Scroll([System.Windows.Automation.ScrollAmount]::NoAmount, $amount)
    return @{ scrolled = $true; direction = $params.direction }
}

function Test-Control($params, $window) {
    $found = $false
    $pending = [Collections.Generic.Stack[object]]::new()
    if ($params.ref) {
        $element = $window.refs[[string]$params.ref]
        if ($element -and (Within-Window $element $window)) { $pending.Push($element) }
    } else { $pending.Push($window.element) }
    $count = 0
    while ($pending.Count -gt 0 -and ++$count -le 1500) {
        $element = $pending.Pop()
        try {
            $info = $element.Current
            if (!(Within-Window $element $window)) { continue }
            $matched = !$params.text
            if ($params.text) {
                $values = @([string]$info.Name)
                if (!$info.IsPassword) {
                    $raw = Get-ControlText $element
                    if ($raw) { $values += $raw }
                }
                foreach ($text in $values) {
                    if (($params.exact -and $text -ceq $params.text) -or
                        (!$params.exact -and $text.IndexOf($params.text, [StringComparison]::OrdinalIgnoreCase) -ge 0)) {
                        $matched = $true; break
                    }
                }
            }
            if ($matched -and ($params.state -in @('attached','detached') -or !$info.IsOffscreen)) { $found = $true; break }
            if (!$params.ref) {
                for ($child = $script:walker.GetFirstChild($element); $child; $child = $script:walker.GetNextSibling($child)) {
                    $pending.Push($child)
                }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException] {}
    }
    if (!$found -and $pending.Count -gt 0) { return $false }
    if ($params.state -in @('hidden','detached')) { return !$found }
    return $found
}

function Press-Key($params, $window) {
    $keys = @{ enter = 13; return = 13; escape = 27; esc = 27; tab = 9; space = 32; ' ' = 32; backspace = 8
        delete = 46; arrowleft = 37; arrowright = 39; arrowup = 38; arrowdown = 40; home = 36; end = 35; pageup = 33; pagedown = 34 }
    $key = [string]$params.key
    if ($key -match '^[a-z0-9]$') { $code = [int][char]$key.ToUpperInvariant() }
    else { $code = $keys[$key] }
    if (!$code) { Fail 'Unsupported Windows key.' }
    $options = @{ shift = 16; ctrl = 17; control = 17; alt = 18 }
    $modifiers = [Collections.Generic.List[byte]]::new()
    foreach ($name in $params.modifiers) {
        $modifier = $options[[string]$name]
        if (!$modifier) { Fail 'Unsupported Windows keyboard modifier.' }
        if (!$modifiers.Contains([byte]$modifier)) { $modifiers.Add([byte]$modifier) }
    }
    if ([MearlWin32]::IsIconic($window.hwnd)) {
        Fail 'The Windows window is minimized. Restore it before sending keyboard input.'
    }
    if (![MearlWin32]::Press($window.hwnd, [byte]$code, $modifiers.ToArray())) {
        Fail 'Keyboard input requires the Windows target window in the foreground and no physical modifier keys held.'
    }
    return @{ pressed = $true; dispatchMode = 'keyboard' }
}

function Upload-Files($params, $window) {
    $element = Get-Reference $window $params.ref
    if (!$element.Current.IsEnabled) { Fail 'The target Windows control is disabled.' }
    $paths = @($params.filePaths | ForEach-Object { [string]$_ })
    if ($paths.Count -eq 0) { Fail 'Supply at least one existing local file path for page_upload.' }
    foreach ($path in $paths) {
        if (![IO.Path]::IsPathRooted($path) -or !(Test-Path -LiteralPath $path -PathType Leaf)) {
            Fail "Desktop upload file does not exist or is not a regular file: $path"
        }
    }
    if ([MearlWin32]::IsIconic($window.hwnd)) {
        Fail 'The Windows window is minimized. Restore it before uploading files.'
    }
    if ([MearlWin32]::GetForegroundWindow() -ne $window.hwnd) {
        [void][MearlWin32]::SetForegroundWindow($window.hwnd)
        for ($i = 0; $i -lt 10 -and [MearlWin32]::GetForegroundWindow() -ne $window.hwnd; $i++) {
            Start-Sleep -Milliseconds 30
        }
    }
    if ([MearlWin32]::GetForegroundWindow() -ne $window.hwnd) {
        Fail 'File upload paste requires the Windows target window in the foreground.'
    }
    try { $element.SetFocus() } catch {}
    Start-Sleep -Milliseconds 40
    if (![MearlWin32]::SetClipboardFiles($paths)) {
        Fail 'Windows could not stage the selected files on the clipboard.'
    }
    if (![MearlWin32]::Press($window.hwnd, [byte]0x56, [byte[]]@(17))) {
        Fail 'File upload paste requires the Windows target window in the foreground and no physical modifier keys held.'
    }
    Start-Sleep -Milliseconds 200
    return @{ uploaded = $true; fileCount = $paths.Count; dispatchMode = 'clipboard' }
}

function Invoke-Request([string]$command, $params) {
    switch ($command) {
        'apps' { return Get-AppOptions }
        'open' { return Open-App $params }
        'alive' {
            $alive = @(foreach ($item in $params.apps) {
                try { (Get-Application $item).processId } catch {}
            })
            foreach ($processId in @($script:attached.Keys)) {
                if ($processId -notin $alive) { $script:attached.Remove($processId) }
            }
            return ,$alive
        }
        'detach' { $script:attached.Remove([int]$params.pid); return $true }
    }
    $target = Get-Application $params
    switch ($command) {
        'release' {
            foreach ($item in $target.windows.Values) { $item.refs.Clear(); $item.ocrRefs.Clear(); $item.capture = $null }
            return $true
        }
        'close' {
            $process = Get-TargetProcess $target
            if (!$process.CloseMainWindow()) { Fail 'The Windows App did not have an enabled main window to close.' }
            if (!$process.WaitForExit(4000)) { throw 'The App is still running. Check for an open window or confirmation dialog.' }
            $script:attached.Remove($target.processId)
            return $true
        }
        'windows' {
            $front = [MearlWin32]::GetForegroundWindow()
            $tabs = @(foreach ($item in (Get-Windows $target)) {
                @{ id = $item.id; tabId = $item.id; kind = 'window'; title = $item.element.Current.Name
                    url = ''; appId = $target.appId; active = ($front -eq $item.hwnd) }
            })
            return @{ tabs = $tabs }
        }
    }
    $window = Get-Window $target $params.tabId
    switch ($command) {
        'snapshot' {
            $window.refs.Clear()
            $window.ocrRefs.Clear()
            $winW = 0; $winH = 0
            try {
                $r = Get-Bounds $window
                $winW = $r.Right - $r.Left
                $winH = $r.Bottom - $r.Top
            } catch {}
            $state = @{
                count = 0; max = $params.maxNodes; depth = $params.depth; truncated = $false
                axTextCount = 0; axTextRects = [Collections.Generic.List[object]]::new()
                windowWidth = $winW; windowHeight = $winH; windowArea = [double]($winW * $winH)
                hasLargeOpaque = $false
            }
            $tree = Read-Node $window.element $window $state 1
            $ocrMode = if ($params.ocr) { [string]$params.ocr } else { 'auto' }
            $warnings = [Collections.Generic.List[string]]::new()
            $ocrCount = 0
            $shouldOcr = $false
            if ($ocrMode -eq 'always') { $shouldOcr = $true }
            elseif ($ocrMode -eq 'auto') {
                $shouldOcr = ($state.count -le 12) -or ($state.axTextCount -le 3 -and $state.windowArea -ge 10000) -or $state.hasLargeOpaque
            }
            if ($shouldOcr -and $state.count -lt $state.max) {
                $ocr = Invoke-WindowOcr $window $state
                if ($ocr.nodes -and $ocr.nodes.Count -gt 0) {
                    $ocrCount = $ocr.nodes.Count
                    $ocrGroup = @{ role = 'group'; name = 'OCR fallback'; children = $ocr.nodes }
                    if ($tree.children) { $tree.children = @($tree.children) + @($ocrGroup) }
                    else { $tree.children = @($ocrGroup) }
                } elseif ($ocrMode -eq 'always' -and $ocr.warning) {
                    $warnings.Add($ocr.warning)
                }
            }
            $res = @{ tree = $tree; truncated = $state.truncated; ocrCount = $ocrCount }
            if ($warnings.Count -gt 0) { $res.warnings = $warnings.ToArray() }
            return $res
        }
        'click' {
            $btn = if ($params.button) { [string]$params.button } else { 'left' }
            $count = if ($params.clickCount) { [int]$params.clickCount } else { 1 }
            $modList = [Collections.Generic.List[byte]]::new()
            if ($params.modifiers) {
                foreach ($m in @($params.modifiers)) {
                    $code = switch (([string]$m).ToLowerInvariant()) {
                        'shift' { [byte]0x10 } 'control' { [byte]0x11 } 'ctrl' { [byte]0x11 } 'alt' { [byte]0x12 } 'meta' { [byte]0x5B } 'win' { [byte]0x5B }
                        default { Fail "Unsupported Windows click modifier: $m" }
                    }
                    if (!$modList.Contains($code)) { $modList.Add($code) }
                }
            }
            $modBytes = $modList.ToArray()
            $forceMouse = [bool]$params.mouseOnly -or $btn -ne 'left' -or $count -gt 1 -or $modBytes.Length -gt 0
            $ocr = $window.ocrRefs[[string]$params.ref]
            if ($ocr) {
                $pt = Get-Point ([string]$params.ref) $window
                if (!$forceMouse) {
                    $action = Get-PointAction $pt $window
                    if ($action) {
                        $window.capture = $null
                        Invoke-Control $action
                        return @{ clicked = $true; target = $params.ref; dispatchMode = 'uia'; via = 'ocr' }
                    }
                }
                if (![MearlWin32]::Click($window.hwnd, $pt.x, $pt.y, $btn, $count, $modBytes)) {
                    Fail 'Physical input requires the Windows target in the foreground and unobstructed endpoints.'
                }
                $window.capture = $null
                return @{ clicked = $true; target = $params.ref; dispatchMode = 'mouse'; via = 'ocr'; button = $btn; clickCount = $count }
            }
            $element = Get-Reference $window $params.ref
            if ($forceMouse) {
                $pt = Get-Point ([string]$params.ref) $window
                if (![MearlWin32]::Click($window.hwnd, $pt.x, $pt.y, $btn, $count, $modBytes)) {
                    Fail 'Physical input requires the Windows target in the foreground and unobstructed endpoints.'
                }
                $window.capture = $null
                return @{ clicked = $true; target = $params.ref; dispatchMode = 'mouse'; button = $btn; clickCount = $count }
            }
            Invoke-Control (Get-ControlAction $element)
            $window.capture = $null
            return @{ clicked = $true; target = $params.ref; dispatchMode = 'uia' }
        }
        'hover' {
            $pt = Get-Point $(if ($params.ref) { [string]$params.ref } else { $params.point }) $window
            if (![MearlWin32]::Hover($window.hwnd, $pt.x, $pt.y)) {
                Fail 'Physical hover requires the Windows target in the foreground and an unobstructed target point.'
            }
            return @{ hovered = $true; dispatchMode = 'mouse' }
        }
        'type' {
            if ([string]$params.ref -eq ':focus') {
                $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
                if ($focused -and (Within-Window $focused $window)) {
                    try {
                        $result = Set-ControlText $focused $params $window
                        $window.capture = $null
                        return $result
                    } catch {}
                }
                if ($params.clearFirst) {
                    if (![MearlWin32]::Press($window.hwnd, 0x41, [byte[]]@(0x11))) {
                        Fail 'Typing into :focus requires the Windows target in the foreground.'
                    }
                    Start-Sleep -Milliseconds 30
                    [void][MearlWin32]::Press($window.hwnd, 0x08, [byte[]]@())
                    Start-Sleep -Milliseconds 30
                }
                if ($params.text -and ![MearlWin32]::TypeText($window.hwnd, [string]$params.text)) {
                    Fail 'Typing into :focus requires the Windows target in the foreground.'
                }
                $window.capture = $null
                return @{ typed = $true; textLength = ([string]$params.text).Length; dispatchMode = 'keyboard' }
            }
            if ($window.ocrRefs[[string]$params.ref]) {
                Fail 'OCR references support page_click, page_hover, and page_drag. Click the target to focus it, then call page_type with selector ":focus".'
            }
            $element = Get-Reference $window $params.ref
            $result = Set-ControlText $element $params $window
            $window.capture = $null
            return $result
        }
        'scroll' {
            $result = Scroll-Window $params $window
            $window.capture = $null
            return $result
        }
        'matches' { return Test-Control $params $window }
        'pressKey' {
            $result = Press-Key $params $window
            $window.capture = $null
            return $result
        }
        'upload' {
            $result = Upload-Files $params $window
            $window.capture = $null
            return $result
        }
        'screenshot' { return Read-Screenshot $window }
        'closeWindow' {
            $pattern = Get-Pattern $window.element ([System.Windows.Automation.WindowPattern]::Pattern)
            if (!$pattern) { Fail 'This Windows window does not expose WindowPattern.' }
            $pattern.Close()
            for ($i = 0; $i -lt 20; $i++) {
                if (!(Get-TargetProcess $target) -or $window.id -notin @((Get-Windows $target).id)) { return @{ closed = $true } }
                Start-Sleep -Milliseconds 100
            }
            throw 'The window is still open. Check for a confirmation dialog.'
        }
        { $_ -in @('drag','clickPoint') } {
            $from = Get-Point $(if ($command -eq 'drag') { $params.from } else { $params.point }) $window
            $to = if ($command -eq 'drag') { Get-Point $params.to $window } else { $from }
            $duration = if ($command -eq 'drag') { [int]$params.durationMs } else { 0 }
            if ($command -eq 'clickPoint') {
                $btn = if ($params.button) { [string]$params.button } else { 'left' }
                $count = if ($params.clickCount) { [int]$params.clickCount } else { 1 }
                $modList = [Collections.Generic.List[byte]]::new()
                if ($params.modifiers) {
                    foreach ($m in @($params.modifiers)) {
                        $code = switch (([string]$m).ToLowerInvariant()) {
                            'shift' { [byte]0x10 } 'control' { [byte]0x11 } 'ctrl' { [byte]0x11 } 'alt' { [byte]0x12 } 'meta' { [byte]0x5B } 'win' { [byte]0x5B }
                            default { Fail "Unsupported Windows click modifier: $m" }
                        }
                        if (!$modList.Contains($code)) { $modList.Add($code) }
                    }
                }
                $modBytes = $modList.ToArray()
                $forceMouse = [bool]$params.mouseOnly -or $btn -ne 'left' -or $count -gt 1 -or $modBytes.Length -gt 0
                if (!$forceMouse) {
                    $action = Get-PointAction $from $window
                    if ($action) {
                        $window.capture = $null
                        Invoke-Control $action
                        return @{ clicked = $true; dispatchMode = 'uia' }
                    }
                }
                if (![MearlWin32]::Click($window.hwnd, $from.x, $from.y, $btn, $count, $modBytes)) {
                    Fail 'Physical input requires the Windows target in the foreground and unobstructed endpoints.'
                }
                $window.capture = $null
                return @{ clicked = $true; dispatchMode = 'mouse'; button = $btn; clickCount = $count }
            }
            if (![MearlWin32]::Drag($window.hwnd, $from.x, $from.y, $to.x, $to.y, $duration)) {
                Fail 'Physical input requires the Windows target in the foreground and unobstructed endpoints.'
            }
            $window.capture = $null
            return @{ dragged = $true }
        }
        default { Fail 'Unknown Windows helper command.' }
    }
}

while ($null -ne ($line = [Console]::ReadLine())) {
    $request = $null
    try {
        $request = ConvertFrom-Json -InputObject $line
        if ($request.deadline -and [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $request.deadline) {
            Fail 'The action deadline passed before dispatch.'
        }
        $response = @{ id = $request.id; result = (Invoke-Request $request.command $request.params) }
    } catch {
        $exception = $_.Exception
        $response = @{ id = $request.id; error = $exception.Message; precondition = [bool]$exception.Data['precondition'] }
    }
    try { [Console]::WriteLine((ConvertTo-Json -InputObject $response -Depth 100 -Compress)) }
    catch { [Console]::WriteLine((@{ id = $request.id; error = 'The Windows result could not be serialized.' } | ConvertTo-Json -Compress)) }
}
