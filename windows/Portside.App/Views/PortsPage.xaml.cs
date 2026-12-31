using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using Portside.App.Helpers;
using Portside.Core.Models;
using Portside.Core.Store;

namespace Portside.App.Views;

public partial class PortsPage : System.Windows.Controls.UserControl
{
    private readonly ServiceStore _store;
    private readonly MainWindow _window;

    public PortsPage(ServiceStore store, MainWindow window)
    {
        _store = store;
        _window = window;
        InitializeComponent();
        _store.PropertyChanged += OnStorePropertyChanged;
        Render();
    }

    private void OnStorePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ServiceStore.FilteredPorts) or nameof(ServiceStore.Ports))
            Dispatcher.InvokeAsync(Render);
    }

    private void Render()
    {
        PortsPanel.Children.Clear();
        var ports = _store.FilteredPorts;
        if (ports.Count == 0)
        {
            PortsPanel.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(_store.Query) ? "No visible TCP listeners." : "No matching ports.",
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                Margin = new Thickness(0, 32, 0, 0),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center
            });
            return;
        }

        foreach (var port in ports)
        {
            var s = _store.ServiceFor(port);
            var row = new Grid { Height = 54 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(74) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(111) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(135) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(154) });

            var link = new Hyperlink(new Run($"{port.Port} ↗"));
            link.Click += (_, _) => UiHelpers.OpenUrl(port.Url);
            var portTb = new TextBlock(link) { VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(portTb, 0);
            row.Children.Add(portTb);

            var ownerStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            ownerStack.Children.Add(new TextBlock { Text = s?.Name ?? port.Name, FontWeight = FontWeights.SemiBold });
            if (s is not null)
            {
                ownerStack.Children.Add(new TextBlock { Text = $"{s.Project} · {port.Name}", FontSize = 11.5, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") });
            }
            else if (!string.IsNullOrEmpty(port.Folder))
            {
                ownerStack.Children.Add(new TextBlock { Text = Service.AbbreviateHome(port.Folder), FontSize = 11.5, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"), TextTrimming = TextTrimming.CharacterEllipsis });
            }
            Grid.SetColumn(ownerStack, 1);
            row.Children.Add(ownerStack);

            var pidsText = new TextBlock { Text = port.Pids, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(pidsText, 2);
            row.Children.Add(pidsText);

            var addrText = new TextBlock { Text = string.Join(", ", port.Addresses), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            Grid.SetColumn(addrText, 3);
            row.Children.Add(addrText);

            var actions = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            var copyBtn = new System.Windows.Controls.Button { Content = "Copy", Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(0, 0, 6, 0), ToolTip = "Copy localhost URL" };
            copyBtn.Click += (_, _) => UiHelpers.CopyText(port.Url.AbsoluteUri);
            actions.Children.Add(copyBtn);

            if (s is not null)
            {
                var showBtn = new System.Windows.Controls.Button { Content = "→", Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(0, 0, 6, 0), ToolTip = "Show saved service" };
                showBtn.Click += (_, _) => { _store.Page = AppSection.Services; _store.Selected = s.Id; };
                var stopBtn = new System.Windows.Controls.Button { Content = "Stop", Padding = new Thickness(8, 3, 8, 3), Foreground = System.Windows.Media.Brushes.Red, IsEnabled = _store.Status(s).State != ServiceState.Stopping };
                stopBtn.Click += (_, _) => _store.Stop(s);
                actions.Children.Add(showBtn);
                actions.Children.Add(stopBtn);
            }
            else if (port.IsDevelopment)
            {
                if (!_store.Services.Any(svc => svc.Port == port.Port))
                {
                    var addBtn = new System.Windows.Controls.Button { Content = "+", Padding = new Thickness(8, 3, 8, 3), Margin = new Thickness(0, 0, 6, 0), ToolTip = "Save as service" };
                    addBtn.Click += (_, _) => _window.OpenAddServiceDialog(port);
                    actions.Children.Add(addBtn);
                }
                var stopBtn = new System.Windows.Controls.Button { Content = "Stop", Padding = new Thickness(8, 3, 8, 3), Foreground = System.Windows.Media.Brushes.Red };
                stopBtn.Click += (_, _) => _store.StopExternal(port);
                actions.Children.Add(stopBtn);
            }
            else
            {
                actions.Children.Add(new TextBlock { Text = "🔒 Read-only", FontSize = 11.5, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"), VerticalAlignment = VerticalAlignment.Center });
            }

            Grid.SetColumn(actions, 4);
            row.Children.Add(actions);

            PortsPanel.Children.Add(row);
            PortsPanel.Children.Add(new Border { Height = 1, Background = (System.Windows.Media.Brush)FindResource("PortsideDividerBrush") });
        }
    }
}
