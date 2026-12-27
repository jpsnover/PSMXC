# A real terminal for a program under test: a pseudo console on Windows, a pty made by script(1) elsewhere. What is
# typed arrives as keys and Ctrl+C as the terminal sends it. Dot-sourced by tests.
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32.SafeHandles;

public sealed class TestTerminal : IDisposable {
    private readonly StringBuilder _text = new StringBuilder();
    private Stream _input, _output;
    private Process _process;
    private IntPtr _console;
    public int Id { get { return _process.Id; } }

    // Everything printed so far, without the escape sequences that move the cursor and set colours.
    public string Text {
        get { lock (_text) return Regex.Replace(_text.ToString(), "\u001b(\\[[0-9;?]*[ -/]*[@-~]|\\][^\u0007\u001b]*(\u0007|\u001b\\\\)|[=>78])", ""); }
    }

    // script(1) gives the command its own pty; what is written to script's input is typed into it.
    public static TestTerminal Script(string[] arguments) {
        var start = new ProcessStartInfo("script") { RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        var terminal = new TestTerminal { _process = Process.Start(start) };
        terminal._input = terminal._process.StandardInput.BaseStream;
        terminal._output = terminal._process.StandardOutput.BaseStream;
        terminal.Listen(true);
        return terminal;
    }

    public static TestTerminal Console(string commandLine) {
        SafeFileHandle inputRead, inputWrite, outputRead, outputWrite;
        Check(CreatePipe(out inputRead, out inputWrite, IntPtr.Zero, 0));
        Check(CreatePipe(out outputRead, out outputWrite, IntPtr.Zero, 0));
        var terminal = new TestTerminal();
        var result = CreatePseudoConsole(new Coord { X = 200, Y = 50 }, inputRead, outputWrite, 0, out terminal._console);
        if (result != 0) throw new Win32Exception(result);
        var size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        var startup = new StartupInfoEx();
        startup.cb = Marshal.SizeOf(typeof(StartupInfoEx));
        // Without this the child takes this process's redirected standard handles, not the pseudo console's.
        startup.dwFlags = 0x100;
        startup.lpAttributeList = Marshal.AllocHGlobal(size);
        Check(InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, ref size));
        Check(UpdateProcThreadAttribute(startup.lpAttributeList, 0, (IntPtr)0x20016, terminal._console, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero));
        ProcessInformation information;
        // A process started with Ctrl+C ignored, as some test runners are, passes that on to its children.
        SetConsoleCtrlHandler(IntPtr.Zero, false);
        Check(CreateProcessW(null, new StringBuilder(commandLine), IntPtr.Zero, IntPtr.Zero, false, 0x80000, IntPtr.Zero, null, ref startup, out information));
        terminal._process = Process.GetProcessById(information.dwProcessId);
        var keep = terminal._process.Handle;
        CloseHandle(information.hThread);
        CloseHandle(information.hProcess);
        inputRead.Dispose();
        outputWrite.Dispose();
        terminal._input = new FileStream(inputWrite, FileAccess.Write, 1);
        terminal._output = new FileStream(outputRead, FileAccess.Read, 1);
        terminal.Listen(false);
        return terminal;
    }

    private void Listen(bool answer) {
        var thread = new Thread(() => {
            var buffer = new byte[4096];
            var decoder = Encoding.UTF8.GetDecoder();
            var characters = new char[4096];
            var asked = 0;
            try {
                int read;
                while ((read = _output.Read(buffer, 0, buffer.Length)) > 0) {
                    var count = decoder.GetChars(buffer, 0, read, characters, 0);
                    int now;
                    lock (_text) {
                        _text.Append(characters, 0, count);
                        now = Regex.Matches(_text.ToString(), "\u001b\\[6n").Count;
                    }
                    // A terminal says where its cursor is when asked. A pseudo console does that itself.
                    for (; answer && asked < now; asked++) Send("\u001b[1;1R");
                }
            } catch (IOException) { } catch (ObjectDisposedException) { }
        }) { IsBackground = true };
        thread.Start();
    }

    public void Send(string text) {
        var bytes = Encoding.UTF8.GetBytes(text);
        lock (_input) { _input.Write(bytes, 0, bytes.Length); _input.Flush(); }
    }

    // Waits until the pattern is in what was printed after position "from"; false after the time limit.
    public bool Wait(string pattern, int from, int milliseconds) {
        var clock = Stopwatch.StartNew();
        while (clock.ElapsedMilliseconds < milliseconds) {
            var text = Text;
            if (text.Length > from && Regex.IsMatch(text.Substring(from), pattern)) return true;
            if (_process.HasExited) { Thread.Sleep(500); text = Text; return text.Length > from && Regex.IsMatch(text.Substring(from), pattern); }
            Thread.Sleep(50);
        }
        return false;
    }

    public bool WaitForExit(int milliseconds) { return _process.WaitForExit(milliseconds); }
    public int ExitCode { get { return _process.ExitCode; } }

    public void Dispose() {
        try { if (!_process.HasExited) _process.Kill(true); } catch (InvalidOperationException) { }
        if (_console != IntPtr.Zero) { ClosePseudoConsole(_console); _console = IntPtr.Zero; }
        _input.Dispose();
        _output.Dispose();
        _process.Dispose();
    }

    private static void Check(bool succeeded) { if (!succeeded) throw new Win32Exception(Marshal.GetLastWin32Error()); }

    [StructLayout(LayoutKind.Sequential)] private struct Coord { public short X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct ProcessInformation { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [StructLayout(LayoutKind.Sequential)] private struct StartupInfoEx {
        public int cb; public IntPtr lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError, lpAttributeList;
    }
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool CreatePipe(out SafeFileHandle read, out SafeFileHandle write, IntPtr attributes, int size);
    [DllImport("kernel32.dll")] private static extern int CreatePseudoConsole(Coord size, SafeFileHandle input, SafeFileHandle output, int flags, out IntPtr console);
    [DllImport("kernel32.dll")] private static extern void ClosePseudoConsole(IntPtr console);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CreateProcessW(string application, StringBuilder commandLine, IntPtr processAttributes, IntPtr threadAttributes, bool inherit, int flags, IntPtr environment, string directory, ref StartupInfoEx startup, out ProcessInformation information);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern bool SetConsoleCtrlHandler(IntPtr routine, bool add);
}
'@

# Runs a script file with this pwsh on a terminal of its own; -NoExit leaves that pwsh at its prompt afterwards.
function Start-TestTerminal([string] $ScriptFile, [switch] $NoExit) {
    $stay = $NoExit ? ' -NoExit' : ''
    $pwsh = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    if ($IsWindows) { return [TestTerminal]::Console("`"$pwsh`" -NoProfile -NoLogo -ExecutionPolicy Bypass$stay -File `"$ScriptFile`"") }
    # The pty of script(1) has no size until it is given one, and PSReadLine divides by its width.
    $command = "stty cols 200 rows 50; exec '$pwsh' -NoProfile -NoLogo$stay -File '$ScriptFile'"
    # util-linux takes the command after -c; the BSD script of macOS takes it as arguments.
    if ($IsMacOS) { return [TestTerminal]::Script(@('-q', '/dev/null', '/bin/sh', '-c', $command)) }
    [TestTerminal]::Script(@('-qfec', $command, '/dev/null'))
}

# The ids of every process below one, so that a test can see afterwards that none of them is left.
function Get-Descendant([int] $Id) {
    $parents = if ($IsWindows) {
        Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId | ForEach-Object { , @([int]$_.ProcessId, [int]$_.ParentProcessId) }
    } else {
        Get-ChildItem /proc -Directory | Where-Object Name -match '^\d+$' | ForEach-Object {
            $stat = Get-Content "$($_.FullName)/stat" -Raw -ErrorAction Ignore
            if ($stat -match '\)\s+\S\s+(\d+)') { , @([int]$_.Name, [int]$Matches[1]) }
        }
    }
    $found = [System.Collections.Generic.List[int]]::new()
    $queue = [System.Collections.Generic.Queue[int]]::new()
    $queue.Enqueue($Id)
    while ($queue.Count) {
        $parent = $queue.Dequeue()
        foreach ($pair in $parents) {
            if ($pair[1] -eq $parent -and -not $found.Contains($pair[0])) { $found.Add($pair[0]); $queue.Enqueue($pair[0]) }
        }
    }
    $found
}
