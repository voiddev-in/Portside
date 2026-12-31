using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Portside.Core.Models;
using Portside.Core.Startup;
using Portside.Core.Store;

namespace Portside.App.Views;

public partial class StartupPage : System.Windows.Controls.UserControl
{
    private readonly ServiceStore _store;
    private readonly MainWindow _window;
    private IReadOnlyList<StartupItem> _items = Array.Empty<StartupItem>();
    private bool _busy;

    public StartupPage(ServiceStore store, MainWindow window)
    {
        _store = store;
        _window = window;
        InitializeComponent();
        _store.StartupRefreshRequested += () => Dispatcher.InvokeAsync(() => RefreshItems());
        Loaded += (_, _) => RefreshItems();
    }

    private void RefreshItems(StartupAction? action = null, StartupItem? target = null)
    {
        if (_busy) return;
        _busy = true;
        FailureText.Visibility = Visibility.Collapsed;

        _ = Task.Run(() =>
        {
            string? error = null;
            if (action is { } act && target is not null)
            {
                try { StartupTools.Perform(act, target); }
                catch (Exception ex) { error = ex.Message; }
            }

            IReadOnlyList<StartupItem> discovered = Array.Empty<StartupItem>();
            try { discovered = StartupTools.Discover(); }
            catch (Exception ex) { error = ex.Message; }

            Dispatcher.InvokeAsync(() =>
            {
                _items = discovered;
                _busy = false;
                if (error is not null)
                {
                    FailureText.Text = error;
                    FailureText.Visibility = Visibility.Visible;
                }
                Render();
                if (action is not null) _store.Refresh();
            });
        });
    }

    private void Render()
    {
        ItemsPanel.Children.Clear();
        var filtered = _items.Where(i => string.IsNullOrEmpty(_store.Query) || i.Name.Contains(_store.Query, StringComparison.OrdinalIgnoreCase)).ToList();

        if (filtered.Count == 0)
        {
            ItemsPanel.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(_store.Query) ? "No supported development services found." : "No matching services.",
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                Margin = new Thickness(0, 18, 0, 0)
            });
            return;
        }

        foreach (var item in filtered)
        {
            var row = new Grid { Height = 64 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(95) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(156) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(122) });

            var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            labels.Children.Add(new TextBlock { Text = item.Name, FontWeight = FontWeights.SemiBold });
            labels.Children.Add(new TextBlock { Text = item.Provider, FontSize = 11.5, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") });
            Grid.SetColumn(labels, 0);
            row.Children.Add(labels);

            var status = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            status.Children.Add(new System.Windows.Shapes.Ellipse
            {
                Width = 7,
                Height = 7,
                Margin = new Thickness(0, 0, 6, 0),
                Fill = new SolidColorBrush(item.Running ? System.Windows.Media.Color.FromRgb(26, 171, 110) : System.Windows.Media.Colors.Gray)
            });
            status.Children.Add(new TextBlock { Text = item.Running ? "Active" : "Stopped" });
            Grid.SetColumn(status, 1);
            row.Children.Add(status);

            var modeMenu = new ContextMenu();
            if (item.AtLogin)
            {
                var manualItem = new MenuItem { Header = "Stop and set manual" };
                manualItem.Click += (_, _) => RefreshItems(StartupAction.Manual, item);
                modeMenu.Items.Add(manualItem);
            }
            else
            {
                var loginItem = new MenuItem { Header = "Start now and at sign-in" };
                loginItem.Click += (_, _) => RefreshItems(StartupAction.Login, item);
                modeMenu.Items.Add(loginItem);
            }
            var modeBtn = new System.Windows.Controls.Button
            {
                Content = $"{(item.AtLogin ? "At sign-in" : "Manual")} ▾",
                Padding = new Thickness(10, 4, 10, 4),
                ContextMenu = modeMenu,
                VerticalAlignment = VerticalAlignment.Center
            };
            modeBtn.Click += (_, _) => { modeMenu.PlacementTarget = modeBtn; modeMenu.IsOpen = true; };
            Grid.SetColumn(modeBtn, 2);
            row.Children.Add(modeBtn);

            FrameworkElement actionBtn;
            if (item.Running)
            {
                var btn = new System.Windows.Controls.Button { Content = "Stop", Padding = new Thickness(10, 4, 10, 4), Foreground = System.Windows.Media.Brushes.Red, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
                btn.Click += (_, _) => RefreshItems(StartupAction.Stop, item);
                actionBtn = btn;
            }
            else if (item.Source == StartupSourceKind.WindowsService)
            {
                var btn = new System.Windows.Controls.Button { Content = item.AtLogin ? "Start" : "Run once", Padding = new Thickness(10, 4, 10, 4), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
                btn.Click += (_, _) => RefreshItems(StartupAction.Run, item);
                actionBtn = btn;
            }
            else
            {
                var btn = new System.Windows.Controls.Button { Content = "Add service", Padding = new Thickness(10, 4, 10, 4), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
                btn.Click += (_, _) => _window.OpenAddServiceDialog();
                actionBtn = btn;
            }
            Grid.SetColumn(actionBtn, 3);
            row.Children.Add(actionBtn);

            ItemsPanel.Children.Add(row);
            ItemsPanel.Children.Add(new Border { Height = 1, Background = (System.Windows.Media.Brush)FindResource("PortsideDividerBrush") });
        }
    }

    private void OnViewProcessesClick(object sender, RoutedEventArgs e) => _store.Page = AppSection.Processes;
    private void OnOpenStartupAppsClick(object sender, RoutedEventArgs e) => _window.OpenGuide("login", openSettings: true);
}
