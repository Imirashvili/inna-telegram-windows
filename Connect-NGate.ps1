$ngate = Join-Path $env:ProgramFiles 'Crypto Pro\NGate\ngateclient.exe'
$ErrorActionPreference = 'Stop'
$stage = 'read-credentials'
trap {
    [Console]::Error.WriteLine('NGATE_FAILURE:' + $stage + ':' + $_.Exception.GetType().Name)
    exit 1
}
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
$credentials = [Console]::In.ReadToEnd() | ConvertFrom-Json
$password = $credentials.password
if (!$password.Length) { throw 'NGate password is missing.' }

if (-not (Test-Path -LiteralPath $ngate -PathType Leaf)) {
    throw "Клиент NGate не найден: $ngate"
}

if ($credentials.login) {
    . (Join-Path $PSScriptRoot 'ngate-profile.ps1')
    $profileState = Set-NgateUsername -Login $credentials.login -Executable $ngate
    if ($profileState -eq 'disconnect-required') { exit 3 }
    if ($profileState -eq 'profile-missing') { exit 4 }
}

Add-Type -AssemblyName System.Windows.Forms

if (-not ('NgateConnectionWindowFinder' -as [type])) {
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class NgateConnectionWindowFinder
{
    private delegate bool WindowCallback(IntPtr window, IntPtr data);

    private const uint WM_NEXTDLGCTL    = 0x0028;
    private const uint WM_CHAR          = 0x0102;
    private const uint WM_GETTEXTLENGTH = 0x000E;
    private const uint BM_CLICK         = 0x00F5;
    private const int  SW_RESTORE       = 9;

    [DllImport("user32.dll")] private static extern bool EnumWindows(WindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr parent, WindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr window, StringBuilder title, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextLength(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] private static extern IntPtr SetFocus(IntPtr window);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint attach, uint attachTo, bool doAttach);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }

    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extraInfo);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfo
    {
        public uint Size;
        public int Width, Height;
        public ushort Planes, BitsPerPixel;
        public uint Compression, ImageSize;
        public int XPixelsPerMeter, YPixelsPerMeter;
        public uint ColorsUsed, ImportantColors;
    }

    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr handle);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr handle);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateDIBSection(
        IntPtr dc, ref BitmapInfo info, uint usage, out IntPtr bits, IntPtr section, uint offset);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(
        IntPtr target, int x, int y, int width, int height, IntPtr source, int left, int top, uint operation);

    private static int[] CapturePixels(int left, int top, int width, int height)
    {
        IntPtr screen = GetDC(IntPtr.Zero);
        if (screen == IntPtr.Zero) return null;

        IntPtr buffer = IntPtr.Zero, bitmap = IntPtr.Zero, previous = IntPtr.Zero;
        try
        {
            buffer = CreateCompatibleDC(screen);
            if (buffer == IntPtr.Zero) return null;
            var info = new BitmapInfo {
                Size = (uint)Marshal.SizeOf(typeof(BitmapInfo)),
                Width = width, Height = -height, Planes = 1, BitsPerPixel = 32
            };
            IntPtr bits;
            bitmap = CreateDIBSection(screen, ref info, 0, out bits, IntPtr.Zero, 0);
            if (bitmap == IntPtr.Zero) return null;
            previous = SelectObject(buffer, bitmap);
            if (previous == IntPtr.Zero || previous == (IntPtr)(-1)) return null;
            if (!BitBlt(buffer, 0, 0, width, height, screen, left, top, 0x00CC0020)) return null;

            var pixels = new int[width * height];
            Marshal.Copy(bits, pixels, 0, pixels.Length);
            return pixels;
        }
        finally
        {
            if (previous != IntPtr.Zero && previous != (IntPtr)(-1)) SelectObject(buffer, previous);
            if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
            if (buffer != IntPtr.Zero) DeleteDC(buffer);
            ReleaseDC(IntPtr.Zero, screen);
        }
    }

    // Bright pixels of the Connect caption at the scale shown in the reference.
    private static readonly string[] ConnectCaption = {
        "..............................................................................................................",
        "..............................................................................................................",
        "..............................................................................................................",
        "......########................................................................................................",
        "......#......#................................................................................................",
        "......#......#................................................................................................",
        "......#......#.....####.....#####....#....#....#####....#....####....#.....#...#....#...#######.#.............",
        "......#......#....##..##....#...#....#...#.....#...#....#...##..##...#.....#...#...##......#....#.............",
        "......#......#...##....#....#...#....#..##.....#...#....#...#....##..#.....#...#...##......#....#.............",
        "......#......#...#......#...#...#....#.##......#...#....#..#......#..#.....#...#..#.#......#....######........",
        "......#......#...#......#...#...#....###.......#...#....####......#..##....#...#.#..#......#....#....##.......",
        "......#......#...#......#...#...#....#.##.....#....#....#..#......#...######...#.#..#......#....#.....#.......",
        "......#......#...##....#...#....#....#..##....#....#....#...#....##........#...##...#......#....#.....#.......",
        "......#......#....##..##..##....#....#...#...##....#....#...##..##.........#...##...#......#....#....##.......",
        "......#......#.....####...########...#....#..#.....#....#....####..........#...#....#......#....######........",
        "..........................#......#............................................................................",
        "..........................#......#............................................................................",
        "..........................#......#............................................................................",
        "..............................................................................................................",
        "..............................................................................................................",
        "..............................................................................................................",
    };

    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr window, int command);

    public static void RequestForeground(IntPtr window)
    {
        if (IsIconic(window)) ShowWindowAsync(window, SW_RESTORE);
        SetForegroundWindow(window);
    }

    public static bool IsForeground(IntPtr window)
    {
        return GetForegroundWindow() == window;
    }

    public static bool TryClickConnect(IntPtr window)
    {
        if (!IsWindowEnabled(window)) return false;
        var button = FindButton(window, "Подключить");
        if (button != IntPtr.Zero && IsWindowEnabled(button))
        {
            ClickButton(button);
            return true;
        }

        // The Qt button may have no native child handle.
        Rect bounds;
        if (GetForegroundWindow() != window || !GetWindowRect(window, out bounds)) return false;

        const int padding = 12;
        int height = ConnectCaption.Length, width = ConnectCaption[0].Length;
        int left = (bounds.Left + bounds.Right - width) / 2 - padding;
        int top = bounds.Top + 128 - padding;
        var center = new Point { X = left + padding + width / 2, Y = top + padding + height / 2 };
        if (GetAncestor(WindowFromPoint(center), 2) != window) return false;

        int frameWidth = width + padding * 2, frameHeight = height + padding * 2;
        int[] captured = CapturePixels(left, top, frameWidth, frameHeight);
        if (captured == null) return false;

        var pixels = new bool[frameHeight, frameWidth];
        for (int y = 0; y < frameHeight; y++)
            for (int x = 0; x < frameWidth; x++)
            {
                int color = captured[y * frameWidth + x];
                pixels[y, x] = (color & 255) > 150 && ((color >> 8) & 255) > 150 &&
                    ((color >> 16) & 255) > 150;
            }

        const int maxDifferences = 45;
        int best = maxDifferences + 1;
        for (int dy = 0; dy <= padding * 2; dy++)
            for (int dx = 0; dx <= padding * 2; dx++)
            {
                int differences = 0;
                for (int y = 0; y < height && differences < best; y++)
                    for (int x = 0; x < width && differences < best; x++)
                        if (pixels[y + dy, x + dx] != (ConnectCaption[y][x] == '#')) differences++;
                if (differences >= best) continue;

                best = differences;
                center = new Point { X = left + dx + width / 2, Y = top + dy + height / 2 };
            }

        if (best > maxDifferences || GetForegroundWindow() != window ||
            GetAncestor(WindowFromPoint(center), 2) != window) return false;

        Point previous;
        bool restore = GetCursorPos(out previous);
        if (!SetCursorPos(center.X, center.Y)) return false;
        try
        {
            mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
            mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            return true;
        }
        finally { if (restore) SetCursorPos(previous.X, previous.Y); }
    }

    public static IntPtr Find(int[] processIds, string expectedTitle)
    {
        IntPtr match = IntPtr.Zero;

        EnumWindows((window, data) =>
        {
            if (!IsWindowVisible(window)) return true;

            uint processId;
            GetWindowThreadProcessId(window, out processId);
            if (Array.IndexOf(processIds, (int)processId) < 0) return true;

            var title = new StringBuilder(256);
            GetWindowText(window, title, title.Capacity);
            if (!string.Equals(title.ToString(), expectedTitle,
                               StringComparison.OrdinalIgnoreCase)) return true;

            match = window;
            return false;
        }, IntPtr.Zero);

        return match;
    }

    public static void Activate(IntPtr dialog)
    {
        ShowWindow(dialog, SW_RESTORE);

        uint pid;
        uint target = GetWindowThreadProcessId(dialog, out pid);
        uint self = GetCurrentThreadId();

        bool attached = target != self && AttachThreadInput(self, target, true);
        BringWindowToTop(dialog);
        SetForegroundWindow(dialog);
        if (attached) AttachThreadInput(self, target, false);
    }

    public static void FocusControl(IntPtr dialog, IntPtr control)
    {
        uint pid;
        uint target = GetWindowThreadProcessId(dialog, out pid);
        uint self = GetCurrentThreadId();

        bool attached = target != self && AttachThreadInput(self, target, true);
        SetFocus(control);
        if (attached) AttachThreadInput(self, target, false);
    }

    public static void FocusDialog(IntPtr dialog)
    {
        SendMessage(dialog, WM_NEXTDLGCTL, dialog, (IntPtr)1);
    }

    public static IntPtr FindEmptyEdit(IntPtr dialog)
    {
        IntPtr found = IntPtr.Zero;

        EnumChildWindows(dialog, (child, data) =>
        {
            var cls = new StringBuilder(64);
            GetClassName(child, cls, cls.Capacity);
            if (!string.Equals(cls.ToString(), "Edit", StringComparison.OrdinalIgnoreCase)) return true;
            if (GetWindowTextLength(child) != 0) return true;

            found = child;
            return false;
        }, IntPtr.Zero);

        return found;
    }

    public static IntPtr FindButton(IntPtr dialog, string text)
    {
        IntPtr found = IntPtr.Zero;

        EnumChildWindows(dialog, (child, data) =>
        {
            var cls = new StringBuilder(64);
            GetClassName(child, cls, cls.Capacity);
            if (!string.Equals(cls.ToString(), "Button", StringComparison.OrdinalIgnoreCase)) return true;

            var caption = new StringBuilder(64);
            GetWindowText(child, caption, caption.Capacity);
            if (!string.Equals(caption.ToString(), text, StringComparison.OrdinalIgnoreCase)) return true;

            found = child;
            return false;
        }, IntPtr.Zero);

        return found;
    }

    public static int TextLength(IntPtr control)
        { return (int)SendMessage(control, WM_GETTEXTLENGTH, IntPtr.Zero, IntPtr.Zero); }

    public static bool Enabled(IntPtr control) { return IsWindowEnabled(control); }

    public static bool Alive(IntPtr window) { return window != IntPtr.Zero && IsWindow(window); }

    public static void TypeText(IntPtr control, string text)
    {
        foreach (char c in text) SendMessage(control, WM_CHAR, (IntPtr)c, (IntPtr)1);
    }

    public static void ClickButton(IntPtr button)
        { SendMessage(button, BM_CLICK, IntPtr.Zero, IntPtr.Zero); }
}
'@
}

function Get-ClipboardSafe {
    try { Get-Clipboard -Raw } catch { $null }
}

function Restore-NgateClipboard {
    param([AllowNull()][string]$PreviousText)

    # Clipboard access can briefly be locked by another process after Ctrl+V.
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            if ([string]::IsNullOrEmpty($PreviousText)) {
                [System.Windows.Forms.Clipboard]::Clear()
            }
            else {
                [System.Windows.Forms.Clipboard]::SetText($PreviousText)
            }
            return
        }
        catch {
            Start-Sleep -Milliseconds 100
        }
    }

    # If restoring the previous text fails, clear the temporary password.
    [System.Windows.Forms.Clipboard]::Clear()
}

function Wait-NgateForeground {
    param([IntPtr]$Window)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    $nextRequest = 0
    while ($timer.Elapsed.TotalSeconds -lt 12 -and
        [NgateConnectionWindowFinder]::Alive($Window)) {
        if ([NgateConnectionWindowFinder]::IsForeground($Window)) {
            Start-Sleep -Milliseconds 250
            if ([NgateConnectionWindowFinder]::IsForeground($Window)) { return $true }
        }
        if ($timer.Elapsed.TotalMilliseconds -ge $nextRequest) {
            [NgateConnectionWindowFinder]::RequestForeground($Window)
            $nextRequest = $timer.Elapsed.TotalMilliseconds + 1500
        }
        Start-Sleep -Milliseconds 150
    }
    return $false
}

[int[]]$existingIds = @(Get-Process -Name ngateclient -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty Id)
if ([NgateConnectionWindowFinder]::Find($existingIds, 'КриптоПро NGate') -eq [IntPtr]::Zero -and
    [NgateConnectionWindowFinder]::Find($existingIds, 'Аутентификация пользователя') -eq [IntPtr]::Zero) {
    Start-Process -FilePath $ngate
}

$connectClicked = $false
$mainWindowSeen = $false
$foregroundMessageShown = $false
$captionMessageShown = $false
Write-Host 'Ищу главное окно NGate или уже открытое окно аутентификации...'

$timer = [Diagnostics.Stopwatch]::StartNew()
while ($timer.Elapsed.TotalSeconds -lt 60) {
    [int[]]$processIds = @(Get-Process -Name ngateclient -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Id)

    $window = [NgateConnectionWindowFinder]::Find($processIds, 'Аутентификация пользователя')
    if ($window -ne [IntPtr]::Zero) {
        $stage = 'activate-dialog'
        Write-Host 'Окно аутентификации найдено.'
        [NgateConnectionWindowFinder]::Activate($window)
        if (-not (Wait-NgateForeground $window)) { exit 5 }

        $edit = [NgateConnectionWindowFinder]::FindEmptyEdit($window)
        $entered = $false
        $stage = 'paste-password'

        if ($edit -ne [IntPtr]::Zero) {
            [NgateConnectionWindowFinder]::FocusControl($window, $edit)
            Start-Sleep -Milliseconds 200
            if (-not (Wait-NgateForeground $window)) { exit 5 }
            [System.Windows.Forms.SendKeys]::SendWait('^a')

            $oldClip = Get-ClipboardSafe
            try {
                Set-Clipboard -Value $password
                if (-not [NgateConnectionWindowFinder]::IsForeground($window)) { exit 5 }
                [System.Windows.Forms.SendKeys]::SendWait('^v')
                Start-Sleep -Milliseconds 400
            }
            finally {
                $stage = 'restore-clipboard'
                Restore-NgateClipboard $oldClip
            }

            $entered = [NgateConnectionWindowFinder]::TextLength($edit) -gt 0

            if (-not $entered) {
                [NgateConnectionWindowFinder]::FocusControl($window, $edit)
                Start-Sleep -Milliseconds 150
                [NgateConnectionWindowFinder]::TypeText($edit, $password)
                Start-Sleep -Milliseconds 300
                $entered = [NgateConnectionWindowFinder]::TextLength($edit) -gt 0
            }
        }
        else {
            # NGate opens this dialog with the password field focused.
            # Moving focus with Tab skips the password field.
            if (-not (Wait-NgateForeground $window)) {
                Write-Warning 'Окно входа NGate не на переднем плане. Введите пароль в нём вручную.'
                exit 5
            }

            $oldClip = Get-ClipboardSafe
            $changedClipboard = $false
            try {
                Set-Clipboard -Value $password -ErrorAction Stop
                $changedClipboard = $true
                if (-not [NgateConnectionWindowFinder]::IsForeground($window)) {
                    Write-Warning 'Окно входа NGate потеряло фокус до вставки пароля.'
                    exit 5
                }

                [System.Windows.Forms.SendKeys]::SendWait('^v')
                Start-Sleep -Milliseconds 400
                $entered = $true
                Write-Host 'Отправил команду вставки в окно NGate.'
            }
            catch {
                Write-Warning 'Не удалось отправить команду вставки. Введите пароль в окне NGate вручную.'
                exit 6
            }
            finally {
                if ($changedClipboard) {
                    $stage = 'restore-clipboard'
                    Restore-NgateClipboard $oldClip
                }
            }
        }


        # ждём активации кнопки ОК и нажимаем её
        $stage = 'submit-dialog'
        $submitted = $false
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($wait.Elapsed.TotalSeconds -lt 3 -and [NgateConnectionWindowFinder]::Alive($window)) {
            $ok = [NgateConnectionWindowFinder]::FindButton($window, 'ОК')
            if ($ok -eq [IntPtr]::Zero) {
                $ok = [NgateConnectionWindowFinder]::FindButton($window, 'OK')
            }
            if ($entered -and $ok -ne [IntPtr]::Zero -and [NgateConnectionWindowFinder]::Enabled($ok)) {
                [NgateConnectionWindowFinder]::ClickButton($ok)
                $submitted = $true
                break
            }
            Start-Sleep -Milliseconds 150
        }

        if (-not $submitted -and $entered -and [NgateConnectionWindowFinder]::Alive($window)) {
            if (-not (Wait-NgateForeground $window)) { exit 9 }
            if (-not [NgateConnectionWindowFinder]::IsForeground($window)) { exit 9 }
            [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
            $submitted = $true
        }

        $stage = 'verify-dialog'
        $wait.Restart()
        while ($wait.Elapsed.TotalSeconds -lt 5 -and [NgateConnectionWindowFinder]::Alive($window)) {
            Start-Sleep -Milliseconds 200
        }

        [pscustomobject]@{
            Found         = $true
            WindowHandle  = $window.ToInt64()
            PasswordSent  = $entered
            Submitted     = $submitted
            DialogClosed  = -not [NgateConnectionWindowFinder]::Alive($window)
        }
        if (!$entered -or !$submitted) { exit 6 }
        if ([NgateConnectionWindowFinder]::Alive($window)) { exit 7 }
        return
    }

    if (-not $connectClicked) {
        $mainWindow = [NgateConnectionWindowFinder]::Find($processIds, 'КриптоПро NGate')
        if ($mainWindow -ne [IntPtr]::Zero) {
            if (-not $mainWindowSeen) {
                $mainWindowSeen = $true
                Write-Host 'Главное окно NGate найдено. Ищу кнопку «Подключить»...'
                [NgateConnectionWindowFinder]::RequestForeground($mainWindow)
            }

            if ([NgateConnectionWindowFinder]::IsForeground($mainWindow)) {
                $connectClicked = [NgateConnectionWindowFinder]::TryClickConnect($mainWindow)
                if ($connectClicked) {
                    Write-Host 'Нажал «Подключить». Жду окно аутентификации...'
                }
                elseif (-not $captionMessageShown) {
                    $captionMessageShown = $true
                    Write-Warning 'Кнопка «Подключить» пока не распознана. Если VPN отключён, можно нажать её вручную.'
                }
            }
            elseif (-not $foregroundMessageShown) {
                $foregroundMessageShown = $true
                Write-Warning 'Переключитесь на окно КриптоПро NGate. Поиск кнопки продолжится автоматически.'
            }
        }
    }

    Start-Sleep -Milliseconds 400
}

if ($mainWindowSeen) {
    Write-Warning 'За 60 секунд окно аутентификации не появилось.'
}
else {
    Write-Warning 'За 60 секунд не удалось найти главное окно NGate.'
}
[pscustomobject]@{ Found = $false; WindowHandle = $null; ConnectClicked = $connectClicked }
exit 8
