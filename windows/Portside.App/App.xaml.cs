using System.Drawing;
using System.Windows;
using Microsoft.Win32;
using Portside.Core.Models;
using Portside.Core.Store;
using Forms = System.Windows.Forms;
using MediaColor = System.Windows.Media.Color;
using MediaBrush = System.Windows.Media.SolidColorBrush;

namespace Portside.App;

public partial class App : System.Windows.Application
{
    private MainWindow? _window;
    private Forms.NotifyIcon? _trayIcon;
    private Forms.ContextMenuStrip? _trayMenu;

    public ServiceStore Store { get; private set; } = null!;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        ApplyTheme();

        Store = new ServiceStore();
        Store.Begin();

        _window = new MainWindow(Store, this);
        SetupTrayIcon();
        _window.Show();
    }

    private void ApplyTheme()
    {
        bool isDark = false;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("AppsUseLightTheme") is int val && val == 0)
                isDark = true;
        }
        catch { }

        if (isDark)
        {
            Resources["PortsideTealBrush"] = new MediaBrush(MediaColor.FromRgb(0x38, 0xC7, 0xBA));
            Resources["PortsideSidebarBrush"] = new MediaBrush(MediaColor.FromRgb(0x1E, 0x21, 0x25));
            Resources["PortsidePanelBrush"] = new MediaBrush(MediaColor.FromRgb(0x24, 0x27, 0x2B));
            Resources["PortsideChipBrush"] = new MediaBrush(MediaColor.FromArgb(0x12, 0xFF, 0xFF, 0xFF));
            Resources["PortsideSubtleBrush"] = new MediaBrush(MediaColor.FromArgb(0x1C, 0xFF, 0xFF, 0xFF));
            Resources["PortsideDividerBrush"] = new MediaBrush(MediaColor.FromArgb(0x22, 0xFF, 0xFF, 0xFF));
            Resources["PortsideTextPrimaryBrush"] = new MediaBrush(MediaColor.FromRgb(0xF0, 0xF2, 0xF5));
            Resources["PortsideTextSecondaryBrush"] = new MediaBrush(MediaColor.FromRgb(0x9E, 0xA6, 0xB2));
        }
    }

    private void SetupTrayIcon()
    {
        _trayMenu = new Forms.ContextMenuStrip();
        _trayMenu.Opening += (_, _) => RebuildTrayMenu();

        Icon trayIcon = SystemIcons.Application;
        try
        {
            var streamInfo = GetResourceStream(new Uri("pack://application:,,,/Assets/Portside.ico"));
            if (streamInfo is not null)
                trayIcon = new Icon(streamInfo.Stream);
        }
        catch { }

        _trayIcon = new Forms.NotifyIcon
        {
            Text = "Portside",
            Icon = trayIcon,
            ContextMenuStrip = _trayMenu,
            Visible = true
        };
        _trayIcon.DoubleClick += (_, _) => ShowWindow();
    }

    private void RebuildTrayMenu()
    {
        if (_trayMenu is null) return;
        _trayMenu.Items.Clear();

        _trayMenu.Items.Add("Open Portside", null, (_, _) => ShowWindow());
        _trayMenu.Items.Add("Listening ports", null, (_, _) => { ShowWindow(); Store.Page = AppSection.Ports; });
        _trayMenu.Items.Add("Running processes", null, (_, _) => { ShowWindow(); Store.Page = AppSection.Processes; });
        _trayMenu.Items.Add("Startup", null, (_, _) => { ShowWindow(); Store.Page = AppSection.Startup; });
        _trayMenu.Items.Add(new Forms.ToolStripSeparator());

        foreach (var project in Store.Projects)
        {
            var header = new Forms.ToolStripMenuItem(project) { Enabled = false };
            _trayMenu.Items.Add(header);

            foreach (var s in Store.Services.Where(svc => svc.Project == project))
            {
                var state = Store.Status(s).State;
                bool canStart = state is ServiceState.Stopped or ServiceState.Failed;
                string verb = canStart ? "Start" : (state == ServiceState.Running ? "Stop" : state.DisplayName());
                var item = new Forms.ToolStripMenuItem($"{verb}  {s.Name}  ·  {s.Port}")
                {
                    Enabled = canStart || state == ServiceState.Running
                };
                item.Click += (_, _) =>
                {
                    if (canStart) Store.Start(s);
                    else if (state == ServiceState.Running) Store.Stop(s);
                };
                _trayMenu.Items.Add(item);
            }
        }

        if (Store.Services.Count > 0)
            _trayMenu.Items.Add(new Forms.ToolStripSeparator());

        _trayMenu.Items.Add("Add service…", null, (_, _) =>
        {
            ShowWindow();
            _window?.OpenAddServiceDialog();
        });
        _trayMenu.Items.Add("Quit Portside", null, (_, _) => _ = QuitApplicationAsync());
    }

    public void ShowWindow()
    {
        if (_window is null) return;
        if (!_window.IsVisible) _window.Show();
        if (_window.WindowState == WindowState.Minimized)
            _window.WindowState = WindowState.Normal;
        _window.Activate();
        Store.Refresh();
    }

    public async Task QuitApplicationAsync()
    {
        if (_window is null) return;

        if (Store.ManagedCount > 0)
        {
            ShowWindow();
            var result = System.Windows.MessageBox.Show(
                _window,
                $"Portside is managing {Store.ManagedCount} service(s). Close the window instead to keep them running in the system tray. External services will keep running.",
                "Stop services and quit?",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);

            if (result != MessageBoxResult.Yes)
                return;

            Store.IsQuitting = true;
            Store.StopManaged();

            var deadline = DateTimeOffset.UtcNow.AddSeconds(8);
            while (Store.ManagedCount > 0 && DateTimeOffset.UtcNow < deadline)
                await Task.Delay(200);

            if (Store.ManagedCount > 0)
            {
                Store.IsQuitting = false;
                Store.Issue = "A service is still shutting down. Check Processes and try again.";
                return;
            }
        }

        if (_trayIcon is not null)
        {
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }
        Store.Dispose();
        _window.ForceClose();
        Shutdown();
    }
}
