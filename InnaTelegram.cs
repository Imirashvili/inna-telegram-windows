using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

internal sealed class InnaTelegramWindow : Form
{
    private readonly Label status = new Label();
    private readonly Button botButton;
    private Process bot;
    private static readonly string Folder = AppDomain.CurrentDomain.BaseDirectory;

    internal InnaTelegramWindow()
    {
        Text = "Inna Telegram";
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        ClientSize = new Size(490, 335);
        AutoScaleMode = AutoScaleMode.Font;
        Font = new Font("Segoe UI", 10);
        BackColor = Color.White;

        var content = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(22, 17, 22, 14)
        };
        Controls.Add(content);

        content.Controls.Add(new Label {
            Text = "Inna Telegram", Font = new Font(Font.FontFamily, 19, FontStyle.Bold),
            AutoSize = true, Margin = new Padding(3, 0, 3, 8)
        });

        botButton = AddButton(content, "Запустить Telegram-бота", StartBot);
        AddButton(content, "Открыть NGate", async (sender, args) =>
            await RunAction((Button)sender, "OpenNgate", "КриптоПро NGate открыт.", "Не удалось открыть NGate. Проверьте, установлен ли корпоративный клиент."));
        AddButton(content, "Открыть админку в Chrome · 9222", async (sender, args) =>
            await RunAction((Button)sender, "OpenChrome", "Админка открыта в Chrome.", "Не удалось открыть админку. Проверьте VPN и доступность порта 9222."));
        AddButton(content, "Настройки подключения", (sender, args) =>
        {
            try { StartPowerShell("Setup", false); }
            catch (Exception error) { ShowError(error.Message); }
        });
        AddButton(content, "Логин и пароль NGate", (sender, args) =>
        {
            try { StartPowerShell("Ngate", false); }
            catch (Exception error) { ShowError(error.Message); }
        });

        status.Text = "Для работы через Telegram запустите бота.";
        status.AutoSize = true;
        status.MaximumSize = new Size(440, 0);
        status.ForeColor = Color.FromArgb(74, 81, 94);
        status.Margin = new Padding(3, 8, 3, 0);
        content.Controls.Add(status);
    }

    private static Button AddButton(TableLayoutPanel panel, string text, EventHandler handler)
    {
        var button = new Button {
            Text = text, Dock = DockStyle.Fill, Height = 35, Margin = new Padding(3, 3, 3, 3),
            UseVisualStyleBackColor = true
        };
        button.Click += handler;
        panel.Controls.Add(button);
        return button;
    }

    private void StartBot(object sender, EventArgs args)
    {
        try {
            if (bot != null && !bot.HasExited) return;
            botButton.Enabled = false;
            bot = StartPowerShell("Run", false);
            var process = bot;
            process.SynchronizingObject = this;
            process.Exited += (source, eventArgs) =>
            {
                botButton.Enabled = true;
                status.Text = process.ExitCode == 0
                    ? "Бот остановлен."
                    : "Бот завершил работу с ошибкой. Проверьте настройки и запустите его снова.";
                process.Dispose();
                bot = null;
            };
            process.EnableRaisingEvents = true;
            if (bot != null) status.Text = "Открыто окно бота. При первом запуске появятся настройки.";
        } catch (Exception error) {
            botButton.Enabled = true;
            ShowError(error.Message);
        }
    }

    private async Task RunAction(Button button, string action, string done, string failure)
    {
        button.Enabled = false;
        status.Text = "Открываю…";
        try {
            using (var process = StartPowerShell(action, true)) {
                await Task.Run(() => process.WaitForExit());
                status.Text = process.ExitCode == 0 ? done : failure;
            }
        } catch (Exception error) {
            ShowError(error.Message);
        } finally {
            button.Enabled = true;
        }
    }

    private static Process StartPowerShell(string action, bool hidden)
    {
        var script = Path.Combine(Folder, "service.ps1");
        var info = new ProcessStartInfo {
            FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
            Arguments = "-NoProfile -STA -File \"" + script + "\" -Action " + action,
            WorkingDirectory = Folder,
            UseShellExecute = !hidden,
            CreateNoWindow = hidden
        };
        return Process.Start(info);
    }

    private void ShowError(string message)
    {
        status.Text = message;
    }

    [STAThread]
    private static int Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (var window = new InnaTelegramWindow()) {
            if (args.Length == 1 && args[0] == "--check") {
                return File.Exists(Path.Combine(Folder, "service.ps1")) &&
                       File.Exists(Path.Combine(Folder, @"runtime\node.exe")) &&
                       File.Exists(Path.Combine(Folder, @"runtime\chrome-win64\chrome.exe")) ? 0 : 1;
            }
            Application.Run(window);
        }
        return 0;
    }
}
