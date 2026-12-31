using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Portside.App.Helpers;
using Portside.App.Views;
using Portside.Core.Models;
using Portside.Core.Store;

namespace Portside.App;

public partial class MainWindow : Window
{
    private readonly ServiceStore _store;
    private readonly App _app;
    private bool _forceClose;
    private bool _showingAlert;

    private readonly ServicesPage _servicesPage;
    private readonly PortsPage _portsPage;
    private readonly ActivityPage _activityPage;
    private readonly StartupPage _startupPage;
    private GuideWindow? _guideWindow;

    public MainWindow(ServiceStore store, App app)
    {
        _store = store;
        _app = app;
        InitializeComponent();

        Closing += OnMainWindowClosing;
        PreviewKeyDown += OnPreviewKeyDown;

        _servicesPage = new ServicesPage(_store, this);
        _portsPage = new PortsPage(_store, this);
        _activityPage = new ActivityPage(_store, this);
        _startupPage = new StartupPage(_store, this);

        var totalBytes = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes;
        TotalRamText.Text = $"{Math.Max(1, totalBytes / 1073741824)} GB RAM";

        _store.PropertyChanged += OnStorePropertyChanged;
        _store.ConfirmationRequested += OnConfirmationRequested;

        RenderAll();
    }

    public void ForceClose()
    {
        _forceClose = true;
        Close();
    }

    private void OnMainWindowClosing(object? sender, CancelEventArgs e)
    {
        if (_forceClose) return;
        e.Cancel = true;
        Hide();
    }

    private void OnStorePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        Dispatcher.InvokeAsync(() =>
        {
            if (e.PropertyName == nameof(ServiceStore.Issue) && _store.Issue is not null)
                ShowIssueAlert();
            RenderAll();
        });
    }

    private bool OnConfirmationRequested(string title, string message, string actionText)
    {
        return Confirm(title, message);
    }

    public bool Confirm(string title, string message)
    {
        return System.Windows.MessageBox.Show(this, message, title, MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes;
    }

    private void ShowIssueAlert()
    {
        if (_showingAlert || _store.Issue is null) return;
        _showingAlert = true;
        try
        {
            System.Windows.MessageBox.Show(this, _store.Issue, "Portside", MessageBoxButton.OK, MessageBoxImage.Information);
            _store.Issue = null;
        }
        finally
        {
            _showingAlert = false;
        }
    }

    private void RenderAll()
    {
        HeaderTitle.Text = _store.Page.Title;
        ServicesCountText.Text = _store.Services.Count.ToString();
        PortsCountText.Text = _store.Ports.Count.ToString();
        ProcessesCountText.Text = _store.VisibleProcesses.Count.ToString();

        PressureText.Text = _store.Pressure;
        PressureDot.Fill = _store.Pressure switch
        {
            "Normal" => new SolidColorBrush(System.Windows.Media.Color.FromRgb(26, 171, 110)),
            "Elevated" => System.Windows.Media.Brushes.Orange,
            "Critical" => System.Windows.Media.Brushes.Red,
            _ => System.Windows.Media.Brushes.Gray
        };

        ulong svcMem = _store.Running.Aggregate(0UL, (acc, s) => acc + _store.Status(s).Memory);
        ServiceMemoryText.Text = UiHelpers.FormatBytes(svcMem);
        SwapText.Text = UiHelpers.FormatBytes(_store.Swap);
        LastUpdateText.Text = _store.LastUpdate is { } dt ? $"Updated {dt.LocalDateTime:T}" : string.Empty;

        HeaderSubtitle.Text = _store.Page.Kind switch
        {
            AppSectionKind.Ports => $"{_store.Ports.Count} TCP ports visible to this account",
            AppSectionKind.Processes => "Processes running under your account",
            AppSectionKind.Startup => "Choose what runs at login and what starts on demand.",
            _ => $"{_store.InSection.Count(s => _store.Status(s).State == ServiceState.Running)} running · {_store.InSection.Count} saved"
        };

        RebuildProjectsSidebar();
        HighlightNav();

        PageHost.Content = _store.Page.Kind switch
        {
            AppSectionKind.Ports => _portsPage,
            AppSectionKind.Processes => _activityPage,
            AppSectionKind.Startup => _startupPage,
            _ => _servicesPage
        };
    }

    private void RebuildProjectsSidebar()
    {
        ProjectsPanel.Children.Clear();
        if (_store.Projects.Count == 0) return;

        ProjectsPanel.Children.Add(new TextBlock
        {
            Text = "PROJECTS",
            FontSize = 10,
            FontWeight = FontWeights.SemiBold,
            Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
            Margin = new Thickness(12, 14, 0, 6)
        });

        foreach (var project in _store.Projects)
        {
            bool active = _store.Page == AppSection.Project(project);
            int count = _store.Services.Count(s => s.Project == project);
            var btn = new System.Windows.Controls.Button
            {
                HorizontalContentAlignment = System.Windows.HorizontalAlignment.Stretch,
                Background = active ? (System.Windows.Media.Brush)FindResource("PortsideChipBrush") : System.Windows.Media.Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Padding = new Thickness(11, 7, 11, 7)
            };

            var grid = new Grid();
            grid.Children.Add(new TextBlock
            {
                Text = project,
                FontSize = 13,
                FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal
            });
            grid.Children.Add(new TextBlock
            {
                Text = count.ToString(),
                FontSize = 11,
                HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
            });

            btn.Content = grid;
            btn.Click += (_, _) => _store.Page = AppSection.Project(project);
            ProjectsPanel.Children.Add(btn);
        }
    }

    private void HighlightNav()
    {
        var activeBrush = (System.Windows.Media.Brush)FindResource("PortsideChipBrush");
        var transparent = System.Windows.Media.Brushes.Transparent;
        NavServicesBtn.Background = _store.Page == AppSection.Services ? activeBrush : transparent;
        NavPortsBtn.Background = _store.Page == AppSection.Ports ? activeBrush : transparent;
        NavProcessesBtn.Background = _store.Page == AppSection.Processes ? activeBrush : transparent;
        NavStartupBtn.Background = _store.Page == AppSection.Startup ? activeBrush : transparent;
    }

    public void OpenAddServiceDialog(Portside.Core.Models.Binding? binding = null) =>
        OpenServiceEditor(_store.CreateDraft(binding), isNew: true);

    public void OpenServiceEditor(Service service, bool isNew)
    {
        var dlg = new ServiceEditorDialog(service, isNew, _store.Projects, s => _store.Save(s), () => OpenGuide("folders"))
        {
            Owner = this
        };
        dlg.ShowDialog();
    }

    public void OpenGuide(string topic = "folders", bool openSettings = false)
    {
        _guideWindow ??= new GuideWindow { Owner = this };
        _guideWindow.ShowTopic(topic, openSettings);
    }

    private void OnNavServices(object sender, RoutedEventArgs e) => _store.Page = AppSection.Services;
    private void OnNavPorts(object sender, RoutedEventArgs e) => _store.Page = AppSection.Ports;
    private void OnNavProcesses(object sender, RoutedEventArgs e) => _store.Page = AppSection.Processes;
    private void OnNavStartup(object sender, RoutedEventArgs e) => _store.Page = AppSection.Startup;
    private void OnOpenGuide(object sender, RoutedEventArgs e) => OpenGuide("folders");
    private void OnRefreshClick(object sender, RoutedEventArgs e) => _store.ManualRefresh();
    private void OnAddServiceClick(object sender, RoutedEventArgs e) => OpenAddServiceDialog();

    private void OnSearchChanged(object sender, TextChangedEventArgs e)
    {
        if (_store.Query != SearchBox.Text)
            _store.Query = SearchBox.Text;
    }

    private void OnPreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.F5)
        {
            _store.ManualRefresh();
            e.Handled = true;
            return;
        }

        if ((Keyboard.Modifiers & ModifierKeys.Control) == 0) return;

        switch (e.Key)
        {
            case Key.D1: _store.Page = AppSection.Services; e.Handled = true; break;
            case Key.D2: _store.Page = AppSection.Ports; e.Handled = true; break;
            case Key.D3: _store.Page = AppSection.Processes; e.Handled = true; break;
            case Key.D4: _store.Page = AppSection.Startup; e.Handled = true; break;
            case Key.N: OpenAddServiceDialog(); e.Handled = true; break;
            case Key.F: SearchBox.Focus(); e.Handled = true; break;
            case Key.R: _store.ManualRefresh(); e.Handled = true; break;
            case Key.W: Hide(); e.Handled = true; break;
            case Key.Q: _ = _app.QuitApplicationAsync(); e.Handled = true; break;
        }
    }
}
