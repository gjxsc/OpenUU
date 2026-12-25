using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

using WpfBrush = System.Windows.Media.Brush;
using WpfBrushes = System.Windows.Media.Brushes;
using WpfButton = System.Windows.Controls.Button;
using WpfCheckBox = System.Windows.Controls.CheckBox;
using WpfClipboard = System.Windows.Clipboard;
using WpfColor = System.Windows.Media.Color;
using WpfComboBox = System.Windows.Controls.ComboBox;
using WpfCursors = System.Windows.Input.Cursors;
using WpfHorizontalAlignment = System.Windows.HorizontalAlignment;
using WpfImage = System.Windows.Controls.Image;
using WpfOrientation = System.Windows.Controls.Orientation;
using WpfTextBox = System.Windows.Controls.TextBox;

namespace OpenUU.AgentMonitor;

using OpenUU.Shared;

/// <summary>
/// 620x680 frameless Acrylic glass flyout window anchored above the Windows system tray,
/// mirroring the macOS Liquid Glass Agent Monitor panel:
/// - Windows 11 native Acrylic transient backdrop (<c>DWMSBT_TRANSIENTWINDOW</c>) + rounded corners
/// - Automatic Reduce Transparency / High Contrast / Lock Screen opaque shield fallback
/// - Fixed-height non-jittering header + equal-width 5-tab bar (no top sync banner)
/// - Full Tasks (with superseded-turn fix, no timeline), Notes (host selector + cascading optional
///   Coding Agent -> Project -> Session + content-only one-click copy), Sources, Authorizations, Connection.
/// </summary>
public sealed class AgentMonitorFlyoutWindow : Window
{
    private const double PreferredWidthDip = 620;
    private const double PreferredHeightDip = 680;
    private const double ScreenEdgeMarginDip = 10;

    private readonly AgentMonitorPanelModel _model;
    private readonly Action _onOpenMainWindow;
    private readonly Dictionary<string, BitmapImage> _iconCache = new(StringComparer.Ordinal);

    private readonly Border _outerRimBorder;
    private readonly Grid _rootGrid;
    private readonly Grid _mainLayoutGrid;
    private readonly Border _privacyShield;
    private readonly Grid _settingsOverlay;
    private readonly Border _headerContainer;
    private readonly Border _sectionPickerContainer;
    private readonly ContentControl _sectionHost;

    private bool _darkMode;
    private bool _reduceTransparency;
    private bool _suppressDeactivateDismiss;
    private bool _isRebuildQueued;
    private string? _copiedNoteId;
    private DateTimeOffset _copiedNoteUntil;

    // Composer transient state
    private string _draftKey = "";
    private string _draftHostKey = "";
    private string? _draftHostDeviceId;
    private string _draftHostDisplayName = "";
    private bool _draftHostConfirmed = true;
    private AgentMonitorSource? _draftSource;
    private string _draftProject = "";
    private string _draftSession = "";
    private string? _draftTaskId;
    private string _draftTitle = "";
    private string _draftContent = "";

    public bool AllowClose { get; set; }

    public AgentMonitorFlyoutWindow(AgentMonitorPanelModel model, Action onOpenMainWindow)
    {
        _model = model;
        _onOpenMainWindow = onOpenMainWindow;

        Title = "Agent 监控";
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        Width = PreferredWidthDip;
        Height = PreferredHeightDip;
        MinWidth = PreferredWidthDip;
        MaxWidth = PreferredWidthDip;
        MinHeight = PreferredHeightDip;
        MaxHeight = PreferredHeightDip;
        Background = new SolidColorBrush(WpfColor.FromRgb(255, 255, 255));
        UseLayoutRounding = true;
        SnapsToDevicePixels = true;

        System.Windows.Shell.WindowChrome.SetWindowChrome(this, new System.Windows.Shell.WindowChrome
        {
            CaptionHeight = 0,
            ResizeBorderThickness = new Thickness(0),
            GlassFrameThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            UseAeroCaptionButtons = false
        });

        _rootGrid = new Grid();
        _mainLayoutGrid = new Grid();
        _mainLayoutGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(84) }); // Fixed header
        _mainLayoutGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });  // Hairline divider
        _mainLayoutGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(48) }); // Fixed 5-tab bar
        _mainLayoutGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        _headerContainer = new Border { Padding = new Thickness(14, 10, 14, 8) };
        Grid.SetRow(_headerContainer, 0);
        _mainLayoutGrid.Children.Add(_headerContainer);

        var divider = new Border { Height = 1, Background = new SolidColorBrush(WpfColor.FromArgb(30, 148, 163, 184)) };
        Grid.SetRow(divider, 1);
        _mainLayoutGrid.Children.Add(divider);

        _sectionPickerContainer = new Border { Padding = new Thickness(14, 7, 14, 7) };
        Grid.SetRow(_sectionPickerContainer, 2);
        _mainLayoutGrid.Children.Add(_sectionPickerContainer);

        _sectionHost = new ContentControl { HorizontalContentAlignment = WpfHorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        Grid.SetRow(_sectionHost, 3);
        _mainLayoutGrid.Children.Add(_sectionHost);

        _privacyShield = BuildPrivacyShield();
        _privacyShield.Visibility = Visibility.Collapsed;

        _settingsOverlay = new Grid { Visibility = Visibility.Collapsed };

        _rootGrid.Children.Add(_mainLayoutGrid);
        _rootGrid.Children.Add(_settingsOverlay);
        _rootGrid.Children.Add(_privacyShield);

        _outerRimBorder = new Border
        {
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Child = _rootGrid
        };
        Content = _outerRimBorder;

        SourceInitialized += OnSourceInitialized;
        Deactivated += OnWindowDeactivated;
        PreviewKeyDown += OnWindowPreviewKeyDown;
        Closing += (_, e) =>
        {
            if (!AllowClose)
            {
                e.Cancel = true;
                HidePanel();
            }
        };

        _model.StateChanged += QueueRebuild;
        RefreshThemeFlags();
        RebuildUI();
    }

    public void ShowNearTray(System.Drawing.Point? anchorScreenPx = null)
    {
        RefreshThemeFlags();
        PositionAboveTray(anchorScreenPx);
        _suppressDeactivateDismiss = true;
        Show();
        ApplyBackdrop();
        Activate();
        RebuildUI();
        Dispatcher.BeginInvoke(() => _suppressDeactivateDismiss = false, System.Windows.Threading.DispatcherPriority.Input);
    }

    public void HidePanel()
    {
        if (IsVisible) Hide();
    }

    public void RefreshBackdropForLockState(bool locked)
    {
        RefreshThemeFlags();
        if (IsVisible) ApplyBackdrop();
        QueueRebuild();
    }

    private void OnSourceInitialized(object? sender, EventArgs e)
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        if (hwnd == IntPtr.Zero) return;

        // Hide from Alt+Tab and Taskbar
        uint exStyle = Win32Interop.GetWindowLong(hwnd, Win32Interop.GWL_EXSTYLE);
        exStyle |= Win32Interop.WS_EX_TOOLWINDOW;
        exStyle &= ~Win32Interop.WS_EX_APPWINDOW;
        Win32Interop.SetWindowLong(hwnd, Win32Interop.GWL_EXSTYLE, exStyle);

        ApplyBackdrop();
    }

    private void ApplyBackdrop()
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        if (hwnd != IntPtr.Zero)
        {
            // Keep crisp native rounded corners and solid opaque background (no Acrylic/blur glass)
            Win32Interop.ApplyFlyoutGlassBackdrop(hwnd, _darkMode, reduceTransparency: true);
        }

        var bg = new SolidColorBrush(_darkMode
            ? WpfColor.FromRgb(24, 26, 32)
            : WpfColor.FromRgb(255, 255, 255));
        Background = bg;
        _outerRimBorder.Background = bg;
        _outerRimBorder.BorderBrush = new SolidColorBrush(_darkMode
            ? WpfColor.FromRgb(56, 62, 74)
            : WpfColor.FromRgb(226, 232, 240));
    }

    private void RefreshThemeFlags()
    {
        _darkMode = Win32Interop.IsSystemAppsDarkTheme();
        _reduceTransparency = !Win32Interop.IsSystemTransparencyEnabled();
    }

    private void PositionAboveTray(System.Drawing.Point? anchorPx)
    {
        var cursorPx = anchorPx ?? System.Windows.Forms.Control.MousePosition;
        var screen = System.Windows.Forms.Screen.FromPoint(cursorPx);
        var wa = screen.WorkingArea;

        double dpiScaleX = 1.0;
        double dpiScaleY = 1.0;
        var src = PresentationSource.FromVisual(this);
        if (src?.CompositionTarget != null)
        {
            dpiScaleX = src.CompositionTarget.TransformToDevice.M11;
            dpiScaleY = src.CompositionTarget.TransformToDevice.M22;
        }
        else
        {
            uint dpi = Win32Interop.GetDpiForWindow(new WindowInteropHelper(this).Handle);
            if (dpi >= 96) dpiScaleX = dpiScaleY = dpi / 96.0;
        }

        double waLeft = wa.Left / dpiScaleX;
        double waTop = wa.Top / dpiScaleY;
        double waRight = wa.Right / dpiScaleX;
        double waBottom = wa.Bottom / dpiScaleY;
        double waWidth = Math.Max(360, waRight - waLeft);
        double waHeight = Math.Max(420, waBottom - waTop);

        double w = Math.Min(PreferredWidthDip, waWidth - ScreenEdgeMarginDip * 2);
        double h = Math.Min(PreferredHeightDip, waHeight - ScreenEdgeMarginDip * 2);

        MinWidth = MaxWidth = Width = Math.Round(w);
        MinHeight = MaxHeight = Height = Math.Round(h);

        double anchorX = cursorPx.X / dpiScaleX;
        double left = Math.Clamp(anchorX - w / 2.0, waLeft + ScreenEdgeMarginDip, waRight - w - ScreenEdgeMarginDip);
        double top = waBottom - h - ScreenEdgeMarginDip;
        if (top < waTop + ScreenEdgeMarginDip) top = waTop + ScreenEdgeMarginDip;

        Left = Math.Round(left);
        Top = Math.Round(top);
    }

    private void OnWindowDeactivated(object? sender, EventArgs e)
    {
        if (_suppressDeactivateDismiss || !IsVisible) return;
        if (!_model.CanDismissPanel) return;
        HidePanel();
    }

    private void OnWindowPreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            if (_model.IsSettingsOverlayOpen)
            {
                _model.IsSettingsOverlayOpen = false;
                RebuildUI();
            }
            else if (_model.NoteDraft != null)
            {
                _model.CancelNoteComposer();
            }
            else
            {
                HidePanel();
            }
            e.Handled = true;
        }
    }

    private void QueueRebuild()
    {
        if (_isRebuildQueued) return;
        _isRebuildQueued = true;
        Dispatcher.BeginInvoke(() =>
        {
            _isRebuildQueued = false;
            if (IsVisible) RebuildUI();
        });
    }

    // MARK: - Palette Helpers

    private WpfBrush TextPrimaryBrush => new SolidColorBrush(_darkMode ? WpfColor.FromRgb(241, 245, 249) : WpfColor.FromRgb(15, 23, 42));
    private WpfBrush TextSecondaryBrush => new SolidColorBrush(_darkMode ? WpfColor.FromRgb(161, 174, 194) : WpfColor.FromRgb(100, 116, 139));
    private WpfBrush AccentBrush => new SolidColorBrush(_darkMode ? WpfColor.FromRgb(56, 189, 248) : WpfColor.FromRgb(2, 132, 199));
    private WpfBrush CardBgBrush => new SolidColorBrush(_darkMode
        ? WpfColor.FromRgb(34, 38, 46)
        : WpfColor.FromRgb(248, 250, 252));
    private WpfBrush SubtleBgBrush => new SolidColorBrush(_darkMode
        ? WpfColor.FromRgb(45, 50, 60)
        : WpfColor.FromRgb(241, 245, 249));
    private WpfBrush CardBorderBrush => new SolidColorBrush(_darkMode
        ? WpfColor.FromRgb(58, 65, 78)
        : WpfColor.FromRgb(226, 232, 240));
    private WpfBrush SuccessBrush => new SolidColorBrush(WpfColor.FromRgb(22, 163, 74));
    private WpfBrush AttentionBrush => new SolidColorBrush(WpfColor.FromRgb(234, 88, 12));
    private WpfBrush CriticalBrush => new SolidColorBrush(WpfColor.FromRgb(220, 38, 38));

    // MARK: - Root UI Rebuild

    private void RebuildUI()
    {
        if (_model.IsScreenLocked)
        {
            _privacyShield.Visibility = Visibility.Visible;
            _mainLayoutGrid.Visibility = Visibility.Collapsed;
            _settingsOverlay.Visibility = Visibility.Collapsed;
            return;
        }

        _privacyShield.Visibility = Visibility.Collapsed;
        _mainLayoutGrid.Visibility = Visibility.Visible;

        RebuildHeader();
        RebuildSectionPicker();

        _sectionHost.Content = _model.SelectedSection switch
        {
            AgentMonitorPanelSection.Tasks => BuildTasksSection(),
            AgentMonitorPanelSection.Notes => BuildNotesSection(),
            AgentMonitorPanelSection.Sources => BuildSourcesSection(),
            AgentMonitorPanelSection.Authorizations => BuildAuthorizationsSection(),
            AgentMonitorPanelSection.Connection => BuildConnectionSection(),
            _ => BuildTasksSection()
        };

        if (_model.IsSettingsOverlayOpen)
        {
            _settingsOverlay.Children.Clear();
            _settingsOverlay.Children.Add(BuildSettingsOverlay());
            _settingsOverlay.Visibility = Visibility.Visible;
        }
        else
        {
            _settingsOverlay.Visibility = Visibility.Collapsed;
        }
    }

    private void RebuildHeader()
    {
        var stack = new StackPanel();

        // Row 1: Title + actions (fixed 34px)
        var row1 = new Grid { Height = 34 };
        row1.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row1.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titleGroup = new StackPanel { Orientation = WpfOrientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var badgeCircle = new Border
        {
            Width = 26,
            Height = 26,
            CornerRadius = new CornerRadius(13),
            Background = AccentBrush,
            Margin = new Thickness(0, 0, 9, 0),
            Child = new TextBlock
            {
                Text = "👁",
                FontSize = 13,
                Foreground = WpfBrushes.White,
                HorizontalAlignment = WpfHorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            }
        };
        titleGroup.Children.Add(badgeCircle);

        var titleTexts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        titleTexts.Children.Add(new TextBlock
        {
            Text = "Agent 监控",
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush
        });
        titleTexts.Children.Add(new TextBlock
        {
            Text = "只读任务状态投影",
            FontSize = 10.5,
            Foreground = TextSecondaryBrush
        });
        titleGroup.Children.Add(titleTexts);
        Grid.SetColumn(titleGroup, 0);
        row1.Children.Add(titleGroup);

        var actions = new StackPanel { Orientation = WpfOrientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        actions.Children.Add(MakePillButton(_model.IsAllMuted ? "🔇" : "🔊", _model.IsAllMuted, () => _model.ToggleAllMuted(), "静音本地通知"));
        actions.Children.Add(MakePillButton("⚙", _model.IsSettingsOverlayOpen, () => { _model.IsSettingsOverlayOpen = true; RebuildUI(); }, "监控面板设置", marginLeft: 6));
        actions.Children.Add(MakePillButton("打开 OpenUU ↗", false, () => _onOpenMainWindow(), "打开原 OpenUU 主窗口", marginLeft: 6));
        Grid.SetColumn(actions, 1);
        row1.Children.Add(actions);

        stack.Children.Add(row1);

        // Row 2: Summary pills (fixed 26px)
        var row2 = new StackPanel
        {
            Orientation = WpfOrientation.Horizontal,
            Height = 26,
            Margin = new Thickness(0, 6, 0, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        row2.Children.Add(MakeSummaryPill($"🖥 {_model.OnlineDeviceCount} 台设备在线", null));
        row2.Children.Add(MakeSummaryPill($"🔔 {_model.ActionableCount} 项待处理", _model.ActionableCount > 0 ? AttentionBrush : null, marginLeft: 8));
        if (_model.UnreadCount > 0)
        {
            row2.Children.Add(MakeSummaryPill($"✉ {_model.UnreadCount} 条未读", AccentBrush, marginLeft: 8));
            var readAll = new WpfButton
            {
                Content = "全部已读",
                FontSize = 11,
                Foreground = AccentBrush,
                Background = WpfBrushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = WpfCursors.Hand,
                Margin = new Thickness(6, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            readAll.Click += (_, _) => _model.MarkAllTasksRead();
            row2.Children.Add(readAll);
        }
        stack.Children.Add(row2);

        _headerContainer.Child = stack;
    }

    private void RebuildSectionPicker()
    {
        var track = new Border
        {
            Height = 32,
            CornerRadius = new CornerRadius(16),
            Background = SubtleBgBrush,
            BorderBrush = CardBorderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(3)
        };

        var grid = new Grid();
        var sections = new[]
        {
            AgentMonitorPanelSection.Tasks,
            AgentMonitorPanelSection.Notes,
            AgentMonitorPanelSection.Sources,
            AgentMonitorPanelSection.Authorizations,
            AgentMonitorPanelSection.Connection
        };

        for (int i = 0; i < sections.Length; i++)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var sec = sections[i];
            bool selected = _model.SelectedSection == sec;
            string label = sec switch
            {
                AgentMonitorPanelSection.Tasks => $"任务 {_model.Tasks.Count}",
                AgentMonitorPanelSection.Notes => _model.ActiveNoteCount > 0 ? $"记事本 {_model.ActiveNoteCount}" : "记事本",
                _ => sec.DisplayName()
            };

            var btn = new WpfButton
            {
                Content = label,
                FontSize = 11.5,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = selected ? TextPrimaryBrush : TextSecondaryBrush,
                Background = selected ? CardBgBrush : WpfBrushes.Transparent,
                BorderBrush = selected ? CardBorderBrush : WpfBrushes.Transparent,
                BorderThickness = new Thickness(selected ? 1 : 0),
                Cursor = WpfCursors.Hand,
                Height = 24,
                Template = CreateRoundedButtonTemplate(12)
            };
            btn.Click += (_, _) =>
            {
                _model.SelectedSection = sec;
                RebuildUI();
            };
            Grid.SetColumn(btn, i);
            grid.Children.Add(btn);
        }

        track.Child = grid;
        _sectionPickerContainer.Child = track;
    }

    // MARK: - Section 1: Tasks (No Timeline, Superseded Turns Fixed)

    private UIElement BuildTasksSection()
    {
        var container = new Grid { Margin = new Thickness(14, 2, 14, 12) };
        container.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Filter bar
        container.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Breadcrumb
        container.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Group tabs
        container.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Content

        // Main 2-pane split (kept in dedicated refs so live search never steals TextBox focus)
        var leftStack = new StackPanel();
        var rightScroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var currentHost = _model.SelectedHostKey != null
            ? _model.ControlledHostSummaries.FirstOrDefault(h => h.HostKey == _model.SelectedHostKey)
            : null;
        var currentAgent = currentHost != null && _model.SelectedAgentSource is { } asrc
            ? currentHost.Agents.FirstOrDefault(a => a.Source == asrc)
            : null;

        void PopulateTaskListAndDetail()
        {
            leftStack.Children.Clear();
            if (currentHost == null)
            {
                var hosts = _model.ControlledHostSummaries;
                if (hosts.Count == 0)
                    leftStack.Children.Add(MakeEmptyCard("暂无被控主机", "请在主窗口连接设备并开启 Coding 模式，或在「连接」页发起观察端连接。"));
                else
                    foreach (var h in hosts) leftStack.Children.Add(BuildHostRowCard(h));
            }
            else if (currentAgent == null)
            {
                if (currentHost.Agents.Count == 0)
                    leftStack.Children.Add(MakeEmptyCard("暂无已启动 Agent", "该被控端目前未检测到活跃的 Coding Agent。"));
                else
                    foreach (var ag in currentHost.Agents) leftStack.Children.Add(BuildAgentRowCard(currentHost, ag));
            }
            else
            {
                var tasks = _model.VisibleTasksForCurrentSelection();
                if (tasks.Count == 0)
                    leftStack.Children.Add(MakeEmptyCard("暂无任务", "当前筛选条件下没有可显示的任务。"));
                else
                    foreach (var t in tasks) leftStack.Children.Add(BuildTaskRowCard(t));
            }
            rightScroll.Content = BuildTaskDetailPane(currentHost, currentAgent);
        }

        // Filter bar
        var filterRow = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var searchBox = MakeSearchTextBox(_model.SearchText, "搜索来源、主机、项目/任务名或别名", val =>
        {
            _model.SearchText = val;
            PopulateTaskListAndDetail();
        });
        Grid.SetColumn(searchBox, 0);
        filterRow.Children.Add(searchBox);

        var sourceCombo = new WpfComboBox
        {
            Width = 110,
            Height = 26,
            FontSize = 11,
            Margin = new Thickness(6, 0, 0, 0)
        };
        sourceCombo.Items.Add("全部来源");
        foreach (var s in AgentMonitorSourceExtensions.AllSources) sourceCombo.Items.Add(s.DisplayName());
        sourceCombo.SelectedIndex = _model.SourceFilter is { } sf ? Array.IndexOf(AgentMonitorSourceExtensions.AllSources, sf) + 1 : 0;
        sourceCombo.SelectionChanged += (_, _) =>
        {
            int idx = sourceCombo.SelectedIndex;
            _model.SourceFilter = idx <= 0 ? null : AgentMonitorSourceExtensions.AllSources[idx - 1];
            RebuildUI();
        };
        Grid.SetColumn(sourceCombo, 1);
        filterRow.Children.Add(sourceCombo);

        var unreadBtn = MakePillButton(_model.UnreadOnly ? "● 仅未读" : "○ 仅未读", _model.UnreadOnly, () =>
        {
            _model.UnreadOnly = !_model.UnreadOnly;
            RebuildUI();
        }, "仅显示未读任务", marginLeft: 6);
        Grid.SetColumn(unreadBtn, 2);
        filterRow.Children.Add(unreadBtn);

        Grid.SetRow(filterRow, 0);
        container.Children.Add(filterRow);

        // Breadcrumb row
        var crumbRow = new StackPanel { Orientation = WpfOrientation.Horizontal, Margin = new Thickness(0, 0, 0, 7) };
        if (currentHost != null)
        {
            crumbRow.Children.Add(MakeLinkButton("‹ 返回", () =>
            {
                if (currentAgent != null) _model.NavigateToHostAgents();
                else _model.NavigateToControlledHosts();
            }));
            crumbRow.Children.Add(new TextBlock { Text = "  ", FontSize = 11 });
        }
        crumbRow.Children.Add(MakeLinkButton("被控主机", () => _model.NavigateToControlledHosts(), bold: currentHost == null));
        if (currentHost != null)
        {
            crumbRow.Children.Add(new TextBlock { Text = " › ", Foreground = TextSecondaryBrush, FontSize = 11, VerticalAlignment = VerticalAlignment.Center });
            crumbRow.Children.Add(MakeLinkButton(currentHost.DisplayName, () => _model.NavigateToHostAgents(), bold: currentAgent == null));
            if (currentAgent == null)
            {
                crumbRow.Children.Add(MakePillButton("🖥 连接整台电脑", false, () =>
                {
                    _model.OpenRemoteDesktopHandler?.Invoke(currentHost.HostKey, currentHost.HostDeviceId);
                }, "打开整台远程桌面", marginLeft: 8));
            }
        }
        if (currentAgent != null && currentHost != null)
        {
            crumbRow.Children.Add(new TextBlock { Text = " › ", Foreground = TextSecondaryBrush, FontSize = 11, VerticalAlignment = VerticalAlignment.Center });
            crumbRow.Children.Add(new TextBlock
            {
                Text = currentAgent.DisplayName,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = TextPrimaryBrush,
                VerticalAlignment = VerticalAlignment.Center
            });
            if (currentAgent.RunningApp is { } rapp && !string.IsNullOrEmpty(rapp.BundleId))
            {
                crumbRow.Children.Add(MakePillButton("↗ 打开此应用", false, () =>
                {
                    _model.OpenRemoteAppHandler?.Invoke(currentHost.HostKey, currentHost.HostDeviceId, currentAgent.Source, rapp.BundleId, rapp.Name);
                }, "通过 OpenUU 打开此远程应用", marginLeft: 8));
            }
        }
        Grid.SetRow(crumbRow, 1);
        container.Children.Add(crumbRow);

        bool atTaskList = currentHost != null && currentAgent != null;
        if (atTaskList)
        {
            var groupRow = new StackPanel { Orientation = WpfOrientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
            foreach (var g in new[] { AgentMonitorTaskGroup.All, AgentMonitorTaskGroup.Pending, AgentMonitorTaskGroup.Abnormal, AgentMonitorTaskGroup.Running, AgentMonitorTaskGroup.Ended })
            {
                int count = _model.CountForGroup(g);
                var gBtn = MakePillButton($"{g.DisplayName()} {count}", _model.SelectedGroup == g, () =>
                {
                    _model.SelectedGroup = g;
                    RebuildUI();
                }, null, marginLeft: g == AgentMonitorTaskGroup.All ? 0 : 6);
                groupRow.Children.Add(gBtn);
            }
            Grid.SetRow(groupRow, 2);
            container.Children.Add(groupRow);
        }

        var bodyGrid = new Grid();
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(236) });
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
        bodyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        PopulateTaskListAndDetail();
        var leftScroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = leftStack };
        Grid.SetColumn(leftScroll, 0);
        bodyGrid.Children.Add(leftScroll);

        Grid.SetColumn(rightScroll, 2);
        bodyGrid.Children.Add(rightScroll);

        Grid.SetRow(bodyGrid, 3);
        container.Children.Add(bodyGrid);
        return container;
    }

    private UIElement BuildHostRowCard(AgentMonitorHostSummary host)
    {
        var card = MakeCardBorder(marginBottom: 7, clickable: true);
        var stack = new StackPanel();
        var top = new DockPanel();
        top.Children.Add(new TextBlock
        {
            Text = host.DisplayName,
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush,
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        stack.Children.Add(top);
        stack.Children.Add(new TextBlock
        {
            Text = $"{host.Agents.Count} 个 Agent · {(host.IsConnected ? "在线" : "已记录")}",
            FontSize = 10.5,
            Foreground = TextSecondaryBrush,
            Margin = new Thickness(0, 3, 0, 0)
        });
        card.Child = stack;
        card.MouseLeftButtonUp += (_, _) => _model.SelectHost(host.HostKey);
        return card;
    }

    private UIElement BuildAgentRowCard(AgentMonitorHostSummary host, AgentMonitorAgentSummary agent)
    {
        var card = MakeCardBorder(marginBottom: 7, clickable: true);
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = MakeSourceIcon(agent.Source, agent.RunningApp?.IconPngB64, 22);
        icon.Margin = new Thickness(0, 0, 8, 0);
        Grid.SetColumn(icon, 0);
        row.Children.Add(icon);

        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        texts.Children.Add(new TextBlock
        {
            Text = agent.DisplayName,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush
        });
        texts.Children.Add(new TextBlock
        {
            Text = $"{agent.TaskCount} 个任务",
            FontSize = 10.5,
            Foreground = TextSecondaryBrush
        });
        Grid.SetColumn(texts, 1);
        row.Children.Add(texts);

        var dots = new StackPanel { Orientation = WpfOrientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (agent.PendingCount > 0) dots.Children.Add(MakeDot(WpfColor.FromRgb(234, 179, 8), agent.PendingCount));
        if (agent.RunningCount > 0) dots.Children.Add(MakeDot(WpfColor.FromRgb(34, 197, 94), agent.RunningCount));
        if (agent.UnseenEndedCount > 0) dots.Children.Add(MakeDot(WpfColor.FromRgb(239, 68, 68), agent.UnseenEndedCount));
        Grid.SetColumn(dots, 2);
        row.Children.Add(dots);

        card.Child = row;
        card.MouseLeftButtonUp += (_, _) => _model.SelectAgent(host.HostKey, agent.Source);
        return card;
    }

    private UIElement BuildTaskRowCard(AgentMonitorTask task)
    {
        bool selected = _model.SelectedTaskId == task.Id;
        var card = MakeCardBorder(marginBottom: 7, clickable: true, selected: selected);
        var stack = new StackPanel();
        stack.Children.Add(new TextBlock
        {
            Text = task.DisplayTaskName,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush,
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        stack.Children.Add(new TextBlock
        {
            Text = $"{task.DisplayProjectName} · {task.Phase.DisplayName()} · {AgentMonitorRelativeTime.Format(task.UpdatedAt, _model.ReferenceTime)}",
            FontSize = 10.5,
            Foreground = PhaseBrush(task.Phase),
            Margin = new Thickness(0, 3, 0, 0),
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        card.Child = stack;
        card.MouseLeftButtonUp += (_, _) => _model.SelectTask(task.Id);
        return card;
    }

    private UIElement BuildTaskDetailPane(AgentMonitorHostSummary? host, AgentMonitorAgentSummary? agent)
    {
        var task = _model.SelectedTask;
        if (task == null)
        {
            string title = host == null ? "选择一台被控主机" : (agent == null ? "选择一个 Coding Agent" : "选择一个任务");
            string msg = "从左侧列表选择项目与会话，查看来源健康、任务元数据与轮次状态；不会读取提示词、回复正文或文件路径。";
            return MakeEmptyCard(title, msg);
        }

        var card = MakeCardBorder(marginBottom: 0);
        var stack = new StackPanel();

        // Title & Status
        var header = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var statusChip = MakeStatusChip(task.Phase.DisplayName(), PhaseBrush(task.Phase));
        DockPanel.SetDock(statusChip, Dock.Right);
        header.Children.Add(statusChip);
        header.Children.Add(new TextBlock
        {
            Text = task.DisplayTaskName,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush,
            TextWrapping = TextWrapping.Wrap
        });
        stack.Children.Add(header);

        // Quick local actions + Note shortcut
        var actionBar = new StackPanel { Orientation = WpfOrientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) };
        actionBar.Children.Add(MakePillButton(_model.IsTaskMuted(task.Id) ? "取消静音" : "静音此任务", _model.IsTaskMuted(task.Id), () => _model.ToggleTaskMuted(task.Id)));
        if (_model.IsTaskUnread(task.Id))
            actionBar.Children.Add(MakePillButton("标为已读", false, () => _model.MarkTaskRead(task.Id), marginLeft: 6));

        int linkedCount = _model.NotesForTask(task).Count;
        actionBar.Children.Add(MakePillButton(linkedCount > 0 ? $"记事本 ({linkedCount})" : "记事本", false, () =>
        {
            string? hostDevId = _model.ControlledHostSummaries.FirstOrDefault(h => h.HostKey == task.HostAlias)?.HostDeviceId;
            _model.OpenNoteComposer(
                scope: AgentMonitorNoteScope.Session,
                hostKey: task.HostAlias,
                hostDeviceId: hostDevId,
                hostDisplayName: _model.DisplayHostName(task.HostAlias),
                source: task.Source,
                projectName: task.DisplayProjectName,
                sessionName: task.DisplayTaskName,
                taskId: task.Id
            );
        }, "针对该会话创建记事本并同步至被控端", marginLeft: 6));
        stack.Children.Add(actionBar);

        // Metadata grid
        var meta = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        meta.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        meta.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var rows = new (string K, string V)[]
        {
            ("来源", task.Source.DisplayName()),
            ("主机", _model.DisplayHostName(task.HostAlias)),
            ("项目", task.DisplayProjectName),
            ("等待分类", task.WaitReason?.DisplayName() ?? "无"),
            ("最近进展", AgentMonitorRelativeTime.Format(task.LastProgressAt, _model.ReferenceTime)),
            ("授权修订", $"r{task.AuthorizationRevision}")
        };
        for (int i = 0; i < (rows.Length + 1) / 2; i++)
            meta.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (int i = 0; i < rows.Length; i++)
        {
            var cell = new StackPanel { Margin = new Thickness(0, 0, 8, 6) };
            cell.Children.Add(new TextBlock { Text = rows[i].K, FontSize = 9.5, Foreground = TextSecondaryBrush });
            cell.Children.Add(new TextBlock { Text = rows[i].V, FontSize = 11, Foreground = TextPrimaryBrush, TextWrapping = TextWrapping.Wrap });
            Grid.SetRow(cell, i / 2);
            Grid.SetColumn(cell, i % 2);
            meta.Children.Add(cell);
        }
        stack.Children.Add(meta);

        // Source health
        var health = _model.Sources.FirstOrDefault(s => s.Source == task.Source);
        if (health != null)
        {
            stack.Children.Add(new TextBlock
            {
                Text = "来源健康",
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = TextPrimaryBrush,
                Margin = new Thickness(0, 2, 0, 5)
            });
            var hc = MakeSubtleBox();
            var hs = new StackPanel();
            var hTop = new DockPanel();
            var hChip = MakeStatusChip(health.Status.DisplayName(), health.Status == AgentMonitorSourceHealthStatus.Ok ? SuccessBrush : TextSecondaryBrush);
            DockPanel.SetDock(hChip, Dock.Right);
            hTop.Children.Add(hChip);
            hTop.Children.Add(new TextBlock { Text = health.Source.DisplayName(), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush });
            hs.Children.Add(hTop);
            hs.Children.Add(new TextBlock { Text = health.Coverage, FontSize = 10.5, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 3, 0, 0), TextWrapping = TextWrapping.Wrap });
            hc.Child = hs;
            stack.Children.Add(hc);
        }

        // Turns list (NO timeline, matching macOS)
        var turns = _model.SessionTurns(task);
        int turnTotal = Math.Max(turns.Count, turns.Count > 0 ? turns.Max(t => t.Number) : 0);
        stack.Children.Add(new TextBlock
        {
            Text = $"轮次 ({turnTotal})",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush,
            Margin = new Thickness(0, 10, 0, 5)
        });
        if (turns.Count == 0)
        {
            stack.Children.Add(new TextBlock { Text = "来源未报告轮次；保持未知，不推断内容。", FontSize = 11, Foreground = TextSecondaryBrush });
        }
        else
        {
            foreach (var turn in turns.AsEnumerable().Reverse())
            {
                var tc = MakeSubtleBox(marginBottom: 6);
                var ts = new StackPanel();
                var tTop = new DockPanel();
                var durText = new TextBlock
                {
                    Text = $"{AgentMonitorRelativeTime.Format(turn.StartedAt, _model.ReferenceTime)} · {AgentMonitorRelativeTime.Duration(turn.Duration(_model.ReferenceTime))}",
                    FontSize = 10,
                    Foreground = TextSecondaryBrush,
                    VerticalAlignment = VerticalAlignment.Center
                };
                DockPanel.SetDock(durText, Dock.Right);
                tTop.Children.Add(durText);

                var tLeft = new StackPanel { Orientation = WpfOrientation.Horizontal };
                tLeft.Children.Add(new TextBlock { Text = $"第 {turn.Number} 轮", FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
                tLeft.Children.Add(MakeStatusChip(turn.Phase.DisplayName(), PhaseBrush(turn.Phase)));
                tTop.Children.Add(tLeft);
                ts.Children.Add(tTop);

                ts.Children.Add(new TextBlock
                {
                    Text = $"等待分类：{turn.WaitReason?.DisplayName() ?? "无"} · 可信度：{turn.Confidence.DisplayName()}",
                    FontSize = 10,
                    Foreground = TextSecondaryBrush,
                    Margin = new Thickness(0, 3, 0, 0)
                });
                tc.Child = ts;
                stack.Children.Add(tc);
            }
        }

        card.Child = stack;
        return card;
    }

    // MARK: - Section 2: Notes (Controlled-Host Selector + Optional Cascading Coding Agent -> Project -> Session)

    private UIElement BuildNotesSection()
    {
        var container = new Grid { Margin = new Thickness(14, 2, 14, 12) };
        container.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        container.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        container.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var notesListStack = new StackPanel();
        void PopulateNotesList()
        {
            notesListStack.Children.Clear();
            var notes = _model.FilteredNotes;
            if (notes.Count == 0 && _model.NoteDraft == null)
            {
                notesListStack.Children.Add(MakeEmptyCard(
                    _model.Notes.Count == 0 ? "暂无记事本" : "没有符合条件的记事本",
                    "可自由创建记事本，选择同步至指定被控端，并按需关联 Coding Agent、项目或会话（也可全部不关联）；支持一键复制正文与跨端同步。"
                ));
            }
            else
            {
                foreach (var note in notes)
                    notesListStack.Children.Add(BuildNoteCard(note));
            }
        }

        // Top search + New Note
        var topRow = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var search = MakeSearchTextBox(_model.NoteSearchText, "搜索记事本标题、内容、Agent、项目或会话", val =>
        {
            _model.NoteSearchText = val;
            PopulateNotesList();
        });
        Grid.SetColumn(search, 0);
        topRow.Children.Add(search);

        var newBtn = MakePrimaryButton("+ 新建记事本", () => _model.OpenNoteComposer());
        newBtn.Margin = new Thickness(8, 0, 0, 0);
        Grid.SetColumn(newBtn, 1);
        topRow.Children.Add(newBtn);
        Grid.SetRow(topRow, 0);
        container.Children.Add(topRow);

        // Filter row
        var filterRow = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var scopeCombo = new WpfComboBox { Width = 84, Height = 24, FontSize = 11, Margin = new Thickness(6, 0, 0, 0) };
        scopeCombo.Items.Add("全部范围");
        scopeCombo.Items.Add("未关联");
        scopeCombo.Items.Add("项目");
        scopeCombo.Items.Add("会话");
        scopeCombo.SelectedIndex = _model.NoteScopeFilter switch
        {
            AgentMonitorNoteScope.General => 1,
            AgentMonitorNoteScope.Project => 2,
            AgentMonitorNoteScope.Session => 3,
            _ => 0
        };
        scopeCombo.SelectionChanged += (_, _) =>
        {
            _model.NoteScopeFilter = scopeCombo.SelectedIndex switch
            {
                1 => AgentMonitorNoteScope.General,
                2 => AgentMonitorNoteScope.Project,
                3 => AgentMonitorNoteScope.Session,
                _ => null
            };
            RebuildUI();
        };
        DockPanel.SetDock(scopeCombo, Dock.Right);
        filterRow.Children.Add(scopeCombo);

        var agentCombo = new WpfComboBox { Width = 108, Height = 24, FontSize = 11 };
        agentCombo.Items.Add("全部 Agent");
        foreach (var s in AgentMonitorSourceExtensions.AllSources) agentCombo.Items.Add(s.DisplayName());
        agentCombo.SelectedIndex = _model.NoteSourceFilter is { } nsf ? Array.IndexOf(AgentMonitorSourceExtensions.AllSources, nsf) + 1 : 0;
        agentCombo.SelectionChanged += (_, _) =>
        {
            _model.NoteSourceFilter = agentCombo.SelectedIndex <= 0 ? null : AgentMonitorSourceExtensions.AllSources[agentCombo.SelectedIndex - 1];
            RebuildUI();
        };
        DockPanel.SetDock(agentCombo, Dock.Right);
        filterRow.Children.Add(agentCombo);

        var statusPills = new StackPanel { Orientation = WpfOrientation.Horizontal };
        statusPills.Children.Add(MakePillButton($"全部 {_model.Notes.Count}", _model.NoteFilter == AgentMonitorNoteFilter.All, () => { _model.NoteFilter = AgentMonitorNoteFilter.All; RebuildUI(); }));
        statusPills.Children.Add(MakePillButton($"进行中 {_model.ActiveNoteCount}", _model.NoteFilter == AgentMonitorNoteFilter.Active, () => { _model.NoteFilter = AgentMonitorNoteFilter.Active; RebuildUI(); }, marginLeft: 6));
        statusPills.Children.Add(MakePillButton($"已完成 {_model.Notes.Count - _model.ActiveNoteCount}", _model.NoteFilter == AgentMonitorNoteFilter.Completed, () => { _model.NoteFilter = AgentMonitorNoteFilter.Completed; RebuildUI(); }, marginLeft: 6));
        filterRow.Children.Add(statusPills);

        Grid.SetRow(filterRow, 1);
        container.Children.Add(filterRow);

        // Scrollable composer + notes list
        var scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var stack = new StackPanel();

        if (_model.NoteDraft is { } draft)
        {
            SyncComposerDraftState(draft);
            stack.Children.Add(BuildNoteComposerCard(draft));
        }

        PopulateNotesList();
        stack.Children.Add(notesListStack);

        scroll.Content = stack;
        Grid.SetRow(scroll, 2);
        container.Children.Add(scroll);
        return container;
    }

    private void SyncComposerDraftState(AgentMonitorNoteDraft draft)
    {
        string key = $"{draft.EditingNoteId ?? "new"}|{draft.HostKey}|{draft.HostDeviceId}|{draft.Source}|{draft.ProjectName}|{draft.SessionName}|{draft.TaskId}";
        if (_draftKey == key) return;
        _draftKey = key;
        _draftHostKey = draft.HostKey;
        _draftHostDeviceId = draft.HostDeviceId;
        _draftHostDisplayName = draft.HostDisplayName;
        _draftHostConfirmed = !draft.RequiresHostSelection;
        _draftSource = draft.Source;
        _draftProject = draft.ProjectName;
        _draftSession = draft.SessionName;
        _draftTaskId = draft.TaskId;
        _draftTitle = draft.Title;
        _draftContent = draft.Content;
    }

    private UIElement BuildNoteComposerCard(AgentMonitorNoteDraft draft)
    {
        var card = MakeCardBorder(marginBottom: 10, selected: true);
        var stack = new StackPanel();

        // Row 1: Title + Target Host Selector
        var row1 = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var availableHosts = _model.AvailableNoteSyncTargetHosts;
        bool needsHostChoice = draft.RequiresHostSelection && !_draftHostConfirmed;

        var hostPickerPanel = new StackPanel { Orientation = WpfOrientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        hostPickerPanel.Children.Add(new TextBlock { Text = "同步至：", FontSize = 10.5, Foreground = TextSecondaryBrush, VerticalAlignment = VerticalAlignment.Center });

        var hostCombo = new WpfComboBox { Width = 178, Height = 24, FontSize = 11 };
        var hostOptions = new List<(string Label, AgentMonitorNoteSyncTargetHost? Host, bool IsPlaceholder)>();
        if (needsHostChoice)
            hostOptions.Add(("请选择同步被控端…", null, true));
        foreach (var h in availableHosts)
            hostOptions.Add(($"{h.DisplayName}{(h.IsConnected ? "（在线）" : "（离线）")}", h, false));
        hostOptions.Add(("仅本机（不同步）", null, false));

        int selectedHostIdx = 0;
        for (int i = 0; i < hostOptions.Count; i++)
        {
            hostCombo.Items.Add(hostOptions[i].Label);
            if (!needsHostChoice)
            {
                if (hostOptions[i].Host is { } h)
                {
                    if ((!string.IsNullOrEmpty(_draftHostDeviceId) && h.HostDeviceId == _draftHostDeviceId)
                        || (!string.IsNullOrEmpty(_draftHostKey) && h.HostKey == _draftHostKey))
                        selectedHostIdx = i;
                }
                else if (!hostOptions[i].IsPlaceholder && string.IsNullOrEmpty(_draftHostKey))
                {
                    selectedHostIdx = i;
                }
            }
        }
        hostCombo.SelectedIndex = selectedHostIdx;
        hostCombo.SelectionChanged += (_, _) =>
        {
            int idx = hostCombo.SelectedIndex;
            if (idx < 0 || idx >= hostOptions.Count) return;
            var picked = hostOptions[idx];
            if (picked.IsPlaceholder) return;
            if (picked.Host is { } h)
            {
                _draftHostKey = h.HostKey;
                _draftHostDeviceId = h.HostDeviceId;
                _draftHostDisplayName = h.DisplayName;
                _draftHostConfirmed = true;
            }
            else
            {
                _draftHostKey = "";
                _draftHostDeviceId = null;
                _draftHostDisplayName = "";
                _draftHostConfirmed = true;
            }
            RebuildUI();
        };
        hostPickerPanel.Children.Add(hostCombo);
        DockPanel.SetDock(hostPickerPanel, Dock.Right);
        row1.Children.Add(hostPickerPanel);

        row1.Children.Add(new TextBlock
        {
            Text = draft.EditingNoteId == null ? "✏ 新建记事本" : "✏ 编辑记事本",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = TextPrimaryBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        stack.Children.Add(row1);

        if (needsHostChoice)
        {
            stack.Children.Add(new TextBlock
            {
                Text = "当前已连接多台被控端，请先选择要同步的被控端，或选择「仅本机（不同步）」。",
                FontSize = 10.5,
                Foreground = AttentionBrush,
                Margin = new Thickness(0, 0, 0, 6)
            });
        }

        // Row 2: Optional cascading Coding Agent -> Project -> Session
        var ctxHeader = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
        if (_draftSource != null || !string.IsNullOrEmpty(_draftProject) || !string.IsNullOrEmpty(_draftSession))
        {
            var clearBtn = MakeLinkButton("清空关联", () =>
            {
                _draftSource = null;
                _draftProject = "";
                _draftSession = "";
                _draftTaskId = null;
                RebuildUI();
            });
            DockPanel.SetDock(clearBtn, Dock.Right);
            ctxHeader.Children.Add(clearBtn);
        }
        ctxHeader.Children.Add(new TextBlock { Text = "关联上下文（均为可选，支持全部不关联）", FontSize = 10, Foreground = TextSecondaryBrush });
        stack.Children.Add(ctxHeader);

        var scopedTasks = string.IsNullOrEmpty(_draftHostKey)
            ? _model.Tasks
            : _model.Tasks.Where(t => t.HostAlias == _draftHostKey).ToList();
        if (scopedTasks.Count == 0) scopedTasks = _model.Tasks;

        var agentTasks = _draftSource is { } ds ? scopedTasks.Where(t => t.Source == ds).ToList() : scopedTasks;
        var availableProjects = agentTasks
            .Select(t => t.DisplayProjectName.Trim())
            .Where(p => !string.IsNullOrEmpty(p))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        var availableSessions = (string.IsNullOrWhiteSpace(_draftProject)
            ? agentTasks
            : agentTasks.Where(t => string.Equals(t.DisplayProjectName, _draftProject.Trim(), StringComparison.OrdinalIgnoreCase)))
            .ToList();

        var ctxGrid = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        ctxGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(136) });
        ctxGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        ctxGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ctxGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        ctxGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // 1. Coding Agent
        var col1 = new StackPanel();
        col1.Children.Add(new TextBlock { Text = "Coding Agent", FontSize = 10, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 0, 0, 2) });
        var srcCombo = new WpfComboBox { Height = 25, FontSize = 11 };
        srcCombo.Items.Add("不关联");
        foreach (var s in AgentMonitorSourceExtensions.AllSources) srcCombo.Items.Add(s.DisplayName());
        srcCombo.SelectedIndex = _draftSource is { } curSrc ? Array.IndexOf(AgentMonitorSourceExtensions.AllSources, curSrc) + 1 : 0;
        srcCombo.SelectionChanged += (_, _) =>
        {
            _draftSource = srcCombo.SelectedIndex <= 0 ? null : AgentMonitorSourceExtensions.AllSources[srcCombo.SelectedIndex - 1];
            _draftTaskId = null;
            RebuildUI();
        };
        col1.Children.Add(srcCombo);
        Grid.SetColumn(col1, 0);
        ctxGrid.Children.Add(col1);

        // 2. Project (editable ComboBox)
        var col2 = new StackPanel();
        col2.Children.Add(new TextBlock { Text = "关联项目", FontSize = 10, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 0, 0, 2) });
        var projCombo = new WpfComboBox { Height = 25, FontSize = 11, IsEditable = true, Text = _draftProject };
        projCombo.Items.Add("");
        foreach (var p in availableProjects) projCombo.Items.Add(p);
        projCombo.LostFocus += (_, _) => { _draftProject = projCombo.Text ?? ""; };
        projCombo.SelectionChanged += (_, _) =>
        {
            if (projCombo.SelectedItem is string s)
            {
                _draftProject = s;
                _draftTaskId = null;
                RebuildUI();
            }
        };
        col2.Children.Add(projCombo);
        Grid.SetColumn(col2, 2);
        ctxGrid.Children.Add(col2);

        // 3. Session (editable ComboBox)
        var col3 = new StackPanel();
        col3.Children.Add(new TextBlock { Text = "关联会话", FontSize = 10, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 0, 0, 2) });
        var sessCombo = new WpfComboBox { Height = 25, FontSize = 11, IsEditable = true, Text = _draftSession };
        sessCombo.Items.Add("");
        foreach (var t in availableSessions) sessCombo.Items.Add(t.DisplayTaskName);
        sessCombo.LostFocus += (_, _) => { _draftSession = sessCombo.Text ?? ""; };
        sessCombo.SelectionChanged += (_, _) =>
        {
            int sIdx = sessCombo.SelectedIndex - 1;
            if (sIdx >= 0 && sIdx < availableSessions.Count)
            {
                var pickedTask = availableSessions[sIdx];
                _draftSource = pickedTask.Source;
                _draftProject = pickedTask.DisplayProjectName;
                _draftSession = pickedTask.DisplayTaskName;
                _draftTaskId = pickedTask.Id;
                RebuildUI();
            }
            else if (sessCombo.SelectedIndex == 0)
            {
                _draftSession = "";
                _draftTaskId = null;
            }
        };
        col3.Children.Add(sessCombo);
        Grid.SetColumn(col3, 4);
        ctxGrid.Children.Add(col3);

        stack.Children.Add(ctxGrid);

        // Title & Content
        stack.Children.Add(new TextBlock { Text = "标题（可选）", FontSize = 10, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 0, 0, 2) });
        var titleBox = new WpfTextBox
        {
            Text = _draftTitle,
            FontSize = 11.5,
            Padding = new Thickness(6, 4, 6, 4),
            Margin = new Thickness(0, 0, 0, 7)
        };
        titleBox.TextChanged += (_, _) => _draftTitle = titleBox.Text ?? "";
        stack.Children.Add(titleBox);

        stack.Children.Add(new TextBlock { Text = "想法内容", FontSize = 10, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 0, 0, 2) });
        var contentBox = new WpfTextBox
        {
            Text = _draftContent,
            FontSize = 11.5,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MinHeight = 82,
            MaxHeight = 140,
            Padding = new Thickness(6, 5, 6, 5),
            Margin = new Thickness(0, 0, 0, 8)
        };
        contentBox.TextChanged += (_, _) => _draftContent = contentBox.Text ?? "";
        stack.Children.Add(contentBox);

        // Buttons: Copy body only | Cancel | Save
        var btnRow = new DockPanel();
        var rightBtns = new StackPanel { Orientation = WpfOrientation.Horizontal };
        rightBtns.Children.Add(MakePillButton("取消", false, () =>
        {
            _draftKey = "";
            _model.CancelNoteComposer();
        }));

        bool hasTargetHost = !string.IsNullOrEmpty(_draftHostKey) || !string.IsNullOrEmpty(_draftHostDeviceId);
        var saveBtn = MakePrimaryButton(hasTargetHost ? "确定保存并同步" : "保存至本机", () =>
        {
            if (needsHostChoice) return;
            _draftProject = projCombo.Text ?? _draftProject;
            _draftSession = sessCombo.Text ?? _draftSession;
            var saved = _model.SaveNote(
                editingNoteId: draft.EditingNoteId,
                hostKey: _draftHostKey,
                hostDeviceId: _draftHostDeviceId,
                hostDisplayName: _draftHostDisplayName,
                source: _draftSource,
                projectName: _draftProject,
                sessionName: _draftSession,
                taskId: _draftTaskId,
                title: _draftTitle,
                content: _draftContent
            );
            if (saved != null) _draftKey = "";
        });
        saveBtn.IsEnabled = !needsHostChoice;
        saveBtn.Margin = new Thickness(6, 0, 0, 0);
        rightBtns.Children.Add(saveBtn);
        DockPanel.SetDock(rightBtns, Dock.Right);
        btnRow.Children.Add(rightBtns);

        var copyBtn = MakePillButton("📋 一键复制", false, () =>
        {
            string body = (_draftContent ?? "").Trim();
            if (!string.IsNullOrEmpty(body))
                TryCopyToClipboard(body, "__draft__");
        }, "仅复制记事本正文（不含标题）");
        btnRow.Children.Add(copyBtn);

        stack.Children.Add(btnRow);
        card.Child = stack;
        return card;
    }

    private UIElement BuildNoteCard(AgentMonitorNote note)
    {
        var card = MakeCardBorder(marginBottom: 8);
        var stack = new StackPanel();

        // Header
        var top = new DockPanel { Margin = new Thickness(0, 0, 0, 5) };
        var chips = new StackPanel { Orientation = WpfOrientation.Horizontal };
        if (note.IsCompleted)
            chips.Children.Add(MakeStatusChip("已完成", SuccessBrush));
        if (note.HasSyncTargetHost)
        {
            string hostLabel = !string.IsNullOrEmpty(note.HostDisplayName) ? note.HostDisplayName : _model.DisplayHostName(note.HostKey);
            string suffix = string.IsNullOrEmpty(hostLabel) ? "" : $" · {hostLabel}";
            var chip = MakeStatusChip((note.SyncedToHostAt != null ? "已同步" : "待同步") + suffix, note.SyncedToHostAt != null ? AccentBrush : AttentionBrush);
            chip.Margin = new Thickness(note.IsCompleted ? 4 : 0, 0, 0, 0);
            chips.Children.Add(chip);
        }
        else
        {
            var chip = MakeStatusChip("仅本机", TextSecondaryBrush);
            chip.Margin = new Thickness(note.IsCompleted ? 4 : 0, 0, 0, 0);
            chips.Children.Add(chip);
        }
        DockPanel.SetDock(chips, Dock.Right);
        top.Children.Add(chips);

        var titleCol = new StackPanel();
        var titleText = new TextBlock
        {
            Text = note.Title,
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = note.IsCompleted ? TextSecondaryBrush : TextPrimaryBrush,
            TextDecorations = note.IsCompleted ? TextDecorations.Strikethrough : null,
            TextWrapping = TextWrapping.Wrap
        };
        titleCol.Children.Add(titleText);
        titleCol.Children.Add(new TextBlock
        {
            Text = note.TargetDisplayLabel,
            FontSize = 10.5,
            Foreground = note.AssociationSummaryParts.Count > 0 ? AccentBrush : TextSecondaryBrush,
            Margin = new Thickness(0, 2, 0, 0)
        });
        top.Children.Add(titleCol);
        stack.Children.Add(top);

        // Body
        if (!string.IsNullOrWhiteSpace(note.Content))
        {
            var bodyBox = MakeSubtleBox(marginBottom: 7);
            bodyBox.Child = new TextBlock
            {
                Text = note.Content,
                FontSize = 11.5,
                Foreground = note.IsCompleted ? TextSecondaryBrush : TextPrimaryBrush,
                TextWrapping = TextWrapping.Wrap
            };
            stack.Children.Add(bodyBox);
        }

        // Actions
        var actions = new DockPanel();
        var rightMeta = new StackPanel { Orientation = WpfOrientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        rightMeta.Children.Add(new TextBlock
        {
            Text = AgentMonitorRelativeTime.Format(note.UpdatedAt, _model.ReferenceTime),
            FontSize = 10,
            Foreground = TextSecondaryBrush,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0)
        });
        var delBtn = MakeLinkButton("删除", () => _model.DeleteNote(note.Id));
        delBtn.Foreground = CriticalBrush;
        rightMeta.Children.Add(delBtn);
        DockPanel.SetDock(rightMeta, Dock.Right);
        actions.Children.Add(rightMeta);

        var leftBtns = new StackPanel { Orientation = WpfOrientation.Horizontal };
        bool justCopied = _copiedNoteId == note.Id && DateTimeOffset.UtcNow < _copiedNoteUntil;
        var copyBtn = MakePillButton(justCopied ? "✓ 已复制" : "一键复制", justCopied, () =>
        {
            if (!string.IsNullOrEmpty(note.CopyableText))
                TryCopyToClipboard(note.CopyableText, note.Id);
        }, "仅复制记事本正文（不含标题）");
        copyBtn.IsEnabled = !string.IsNullOrEmpty(note.CopyableText);
        leftBtns.Children.Add(copyBtn);

        leftBtns.Children.Add(MakePillButton(note.IsCompleted ? "标记未完成" : "完成", false, () => _model.ToggleNoteCompleted(note.Id), marginLeft: 6));
        leftBtns.Children.Add(MakePillButton("编辑", false, () =>
        {
            _draftKey = "";
            _model.OpenNoteComposer(editing: note);
        }, marginLeft: 6));
        actions.Children.Add(leftBtns);

        stack.Children.Add(actions);
        card.Child = stack;
        return card;
    }

    private void TryCopyToClipboard(string text, string id)
    {
        try
        {
            WpfClipboard.SetText(text);
            _copiedNoteId = id;
            _copiedNoteUntil = DateTimeOffset.UtcNow.AddSeconds(1.5);
            RebuildUI();
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(1.6) };
            timer.Tick += (_, _) =>
            {
                timer.Stop();
                if (_copiedNoteId == id)
                {
                    _copiedNoteId = null;
                    if (IsVisible) RebuildUI();
                }
            };
            timer.Start();
        }
        catch
        {
        }
    }

    // MARK: - Section 3: Sources

    private UIElement BuildSourcesSection()
    {
        var scroll = new ScrollViewer { Margin = new Thickness(14, 2, 14, 12), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var stack = new StackPanel();

        var hosts = _model.ControlledHostSummaries;
        if (hosts.Count > 0)
        {
            stack.Children.Add(new TextBlock { Text = "被控端与已启动的 Coding Agent", FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 0, 0, 8) });
            foreach (var host in hosts)
            {
                var card = MakeCardBorder(marginBottom: 8);
                var hs = new StackPanel();
                hs.Children.Add(new TextBlock { Text = $"{host.DisplayName}（{host.Agents.Count} 个已启动 Agent）", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 0, 0, 5) });
                if (host.Agents.Count == 0)
                {
                    hs.Children.Add(new TextBlock { Text = "当前未检测到已启动的 Coding Agent。", FontSize = 11, Foreground = TextSecondaryBrush });
                }
                else
                {
                    foreach (var ag in host.Agents)
                    {
                        var row = MakeSubtleBox(marginBottom: 4);
                        row.Child = new TextBlock { Text = $"{ag.DisplayName} · {ag.TaskCount} 个任务", FontSize = 11.5, Foreground = TextPrimaryBrush };
                        hs.Children.Add(row);
                    }
                }
                card.Child = hs;
                stack.Children.Add(card);
            }
        }

        stack.Children.Add(new TextBlock { Text = "13 个来源健康覆盖", FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 6, 0, 8) });
        foreach (var s in _model.Sources)
        {
            var card = MakeCardBorder(marginBottom: 6);
            var dp = new DockPanel();
            var chip = MakeStatusChip(s.Status.DisplayName(), s.Status == AgentMonitorSourceHealthStatus.Ok ? SuccessBrush : TextSecondaryBrush);
            DockPanel.SetDock(chip, Dock.Right);
            dp.Children.Add(chip);
            var left = new StackPanel();
            left.Children.Add(new TextBlock { Text = s.Source.DisplayName(), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush });
            left.Children.Add(new TextBlock { Text = s.Coverage, FontSize = 10.5, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 2, 0, 0) });
            dp.Children.Add(left);
            card.Child = dp;
            stack.Children.Add(card);
        }

        scroll.Content = stack;
        return scroll;
    }

    // MARK: - Section 4: Authorizations

    private UIElement BuildAuthorizationsSection()
    {
        var scroll = new ScrollViewer { Margin = new Thickness(14, 2, 14, 12), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var stack = new StackPanel();

        if (_model.PendingHostSubscription is { Pending: true } pending)
        {
            var pCard = MakeCardBorder(marginBottom: 10, selected: true);
            var ps = new StackPanel();
            ps.Children.Add(new TextBlock { Text = $"待审批监控订阅 · {pending.SubjectAlias}", FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush });
            ps.Children.Add(new TextBlock { Text = $"请求范围：{pending.ScopeSummary}", FontSize = 11, Foreground = TextSecondaryBrush, Margin = new Thickness(0, 4, 0, 8) });
            var btns = new StackPanel { Orientation = WpfOrientation.Horizontal };
            btns.Children.Add(MakePrimaryButton("批准订阅", () => _model.ApprovePendingSubscriptionHandler?.Invoke(pending)));
            btns.Children.Add(MakePillButton("拒绝", false, () => _model.RejectPendingSubscriptionHandler?.Invoke(pending), marginLeft: 8));
            ps.Children.Add(btns);
            pCard.Child = ps;
            stack.Children.Add(pCard);
        }

        if (_model.Authorizations.Count == 0)
        {
            stack.Children.Add(MakeEmptyCard("暂无设备授权记录", "建立观察端连接或批准订阅后，逐设备授权与一键撤销会显示在这里。"));
        }
        else
        {
            foreach (var auth in _model.Authorizations)
            {
                var card = MakeCardBorder(marginBottom: 8);
                var s = new StackPanel();
                var top = new DockPanel();
                bool active = auth.IsActive(_model.ReferenceTime);
                var statusChip = MakeStatusChip(auth.IsRevoked ? "已撤销" : (active ? "有效" : "已过期"), auth.IsRevoked ? CriticalBrush : (active ? SuccessBrush : AttentionBrush));
                DockPanel.SetDock(statusChip, Dock.Right);
                top.Children.Add(statusChip);
                top.Children.Add(new TextBlock
                {
                    Text = $"{_model.DisplayHostName(auth.HostAlias)} · {(auth.IsObserverRole ? "观察端" : "本机 Host")} (r{auth.Revision})",
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = TextPrimaryBrush
                });
                s.Children.Add(top);
                s.Children.Add(new TextBlock
                {
                    Text = $"范围：{(auth.Scopes.Count == 0 ? "—" : string.Join("、", auth.Scopes))}",
                    FontSize = 10.5,
                    Foreground = TextSecondaryBrush,
                    Margin = new Thickness(0, 4, 0, 6),
                    TextWrapping = TextWrapping.Wrap
                });
                if (active)
                {
                    var rev = MakePillButton("撤销授权", false, () => _model.RevokeAuthorizationHandler?.Invoke(auth));
                    rev.Foreground = CriticalBrush;
                    rev.HorizontalAlignment = WpfHorizontalAlignment.Left;
                    s.Children.Add(rev);
                }
                card.Child = s;
                stack.Children.Add(card);
            }
        }

        scroll.Content = stack;
        return scroll;
    }

    // MARK: - Section 5: Connection

    private UIElement BuildConnectionSection()
    {
        var scroll = new ScrollViewer { Margin = new Thickness(14, 2, 14, 12), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var stack = new StackPanel();

        // Runtime status summary card
        var statusCard = MakeCardBorder(marginBottom: 10);
        var ss = new StackPanel();
        ss.Children.Add(new TextBlock { Text = "运行时状态", FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 0, 0, 6) });
        var obs = _model.ObserverRuntimeStatus;
        var host = _model.HostRuntimeStatus;
        ss.Children.Add(new TextBlock
        {
            Text = $"观察端：{(obs?.Connected == true ? (obs.Authorized ? "已连接且已授权" : "已连接（等待授权）") : "未连接")}   |   本机 Host：{(host?.HostAgentEnabled == true ? "已启用" : "未启用")}",
            FontSize = 11.5,
            Foreground = TextPrimaryBrush
        });
        if (!string.IsNullOrEmpty(obs?.LinkMode))
        {
            ss.Children.Add(new TextBlock
            {
                Text = $"传输路径：{obs.LinkMode} · {obs.LinkTransport ?? "—"} · RTT {obs.RttMs ?? 0}ms",
                FontSize = 10.5,
                Foreground = TextSecondaryBrush,
                Margin = new Thickness(0, 4, 0, 0)
            });
        }
        if (!string.IsNullOrEmpty(_model.LastConnectionFeedback))
        {
            ss.Children.Add(new TextBlock
            {
                Text = _model.LastConnectionFeedback,
                FontSize = 10.5,
                Foreground = AccentBrush,
                Margin = new Thickness(0, 4, 0, 0),
                TextWrapping = TextWrapping.Wrap
            });
        }
        var refreshBtn = MakePillButton("刷新状态", false, () => _model.RefreshRuntimeHandler?.Invoke());
        refreshBtn.HorizontalAlignment = WpfHorizontalAlignment.Left;
        refreshBtn.Margin = new Thickness(0, 8, 0, 0);
        ss.Children.Add(refreshBtn);
        statusCard.Child = ss;
        stack.Children.Add(statusCard);

        // Manual Observer connect form
        var formCard = MakeCardBorder(marginBottom: 8);
        var fs = new StackPanel();
        fs.Children.Add(new TextBlock { Text = "连接远端被控端（观察端）", FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, Margin = new Thickness(0, 0, 0, 8) });

        fs.Children.Add(new TextBlock { Text = "设备码 / IP / 票据", FontSize = 10, Foreground = TextSecondaryBrush });
        var targetBox = new WpfTextBox { Text = _model.ObserverTargetInput, FontSize = 11.5, Padding = new Thickness(6, 4, 6, 4), Margin = new Thickness(0, 2, 0, 6) };
        targetBox.TextChanged += (_, _) => _model.ObserverTargetInput = targetBox.Text ?? "";
        fs.Children.Add(targetBox);

        var row = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var pCol = new StackPanel();
        pCol.Children.Add(new TextBlock { Text = "端口", FontSize = 10, Foreground = TextSecondaryBrush });
        var portBox = new WpfTextBox { Text = _model.ObserverPortInput, FontSize = 11.5, Padding = new Thickness(6, 4, 6, 4), Margin = new Thickness(0, 2, 0, 0) };
        portBox.TextChanged += (_, _) => _model.ObserverPortInput = portBox.Text ?? "39481";
        pCol.Children.Add(portBox);
        Grid.SetColumn(pCol, 0);
        row.Children.Add(pCol);

        var pinCol = new StackPanel();
        pinCol.Children.Add(new TextBlock { Text = "访问密码（已信任设备可留空）", FontSize = 10, Foreground = TextSecondaryBrush });
        var pinBox = new WpfTextBox { Text = _model.ObserverPinInput, FontSize = 11.5, Padding = new Thickness(6, 4, 6, 4), Margin = new Thickness(0, 2, 0, 0) };
        pinBox.TextChanged += (_, _) => _model.ObserverPinInput = pinBox.Text ?? "";
        pinCol.Children.Add(pinBox);
        Grid.SetColumn(pinCol, 2);
        row.Children.Add(pinCol);
        fs.Children.Add(row);

        var btnRow = new StackPanel { Orientation = WpfOrientation.Horizontal };
        btnRow.Children.Add(MakePrimaryButton("发起观察端连接", () =>
        {
            ushort port = ushort.TryParse(_model.ObserverPortInput, out ushort p) ? p : (ushort)39481;
            _model.ConnectObserverHandler?.Invoke(_model.ObserverTargetInput, port, _model.ObserverPinInput, "");
        }));
        if (obs?.Connected == true)
        {
            btnRow.Children.Add(MakePillButton("断开观察端", false, () => _model.DisconnectObserverHandler?.Invoke(), marginLeft: 8));
        }
        fs.Children.Add(btnRow);

        formCard.Child = fs;
        stack.Children.Add(formCard);

        scroll.Content = stack;
        return scroll;
    }

    // MARK: - Settings Overlay & Privacy Shield

    private UIElement BuildSettingsOverlay()
    {
        var backdrop = new Grid { Background = new SolidColorBrush(WpfColor.FromArgb(120, 0, 0, 0)) };
        var card = MakeCardBorder(marginBottom: 0);
        card.Width = 420;
        card.VerticalAlignment = VerticalAlignment.Center;
        card.HorizontalAlignment = WpfHorizontalAlignment.Center;
        card.Background = new SolidColorBrush(_darkMode ? WpfColor.FromRgb(30, 34, 42) : WpfColor.FromRgb(255, 255, 255));

        var s = new StackPanel();
        var head = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
        var closeBtn = MakePillButton("完成", false, () => { _model.IsSettingsOverlayOpen = false; RebuildUI(); });
        DockPanel.SetDock(closeBtn, Dock.Right);
        head.Children.Add(closeBtn);
        head.Children.Add(new TextBlock { Text = "Agent 监控面板设置", FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, VerticalAlignment = VerticalAlignment.Center });
        s.Children.Add(head);

        var leftClickChk = new WpfCheckBox
        {
            Content = "托盘左键单击打开原菜单（右键始终为原菜单）",
            IsChecked = _model.LeftClickOpensMenuPreference,
            Foreground = TextPrimaryBrush,
            FontSize = 11.5,
            Margin = new Thickness(0, 4, 0, 6)
        };
        leftClickChk.Checked += (_, _) => _model.OnLeftClickPreferenceChanged?.Invoke(true);
        leftClickChk.Unchecked += (_, _) => _model.OnLeftClickPreferenceChanged?.Invoke(false);
        s.Children.Add(leftClickChk);

        var hotkeyChk = new WpfCheckBox
        {
            Content = "启用全局快捷键 Ctrl + Shift + A 展开/收起面板",
            IsChecked = _model.EnableGlobalHotkeyPreference,
            Foreground = TextPrimaryBrush,
            FontSize = 11.5,
            Margin = new Thickness(0, 2, 0, 6)
        };
        hotkeyChk.Checked += (_, _) => _model.OnGlobalHotkeyPreferenceChanged?.Invoke(true);
        hotkeyChk.Unchecked += (_, _) => _model.OnGlobalHotkeyPreferenceChanged?.Invoke(false);
        s.Children.Add(hotkeyChk);

        var hideTitlesChk = new WpfCheckBox
        {
            Content = "隐藏真实会话标题（仅显示脱敏安全别名）",
            IsChecked = _model.HideSessionTitlesPreference,
            Foreground = TextPrimaryBrush,
            FontSize = 11.5,
            Margin = new Thickness(0, 2, 0, 12)
        };
        hideTitlesChk.Checked += (_, _) =>
        {
            _model.HideSessionTitlesPreference = true;
            _model.OnTitlePreferencesChanged?.Invoke(_model.AllowToolDisplayTitlesPreference, true);
        };
        hideTitlesChk.Unchecked += (_, _) =>
        {
            _model.HideSessionTitlesPreference = false;
            _model.OnTitlePreferencesChanged?.Invoke(_model.AllowToolDisplayTitlesPreference, false);
        };
        s.Children.Add(hideTitlesChk);

        var disableBtn = MakePillButton("关闭 Agent 监控（恢复原托盘行为）", false, () =>
        {
            _model.IsSettingsOverlayOpen = false;
            _model.OnDisableMonitoringRequested?.Invoke();
        });
        disableBtn.Foreground = CriticalBrush;
        disableBtn.HorizontalAlignment = WpfHorizontalAlignment.Left;
        s.Children.Add(disableBtn);

        card.Child = s;
        backdrop.Children.Add(card);
        return backdrop;
    }

    private Border BuildPrivacyShield()
    {
        var shield = new Border
        {
            Background = new SolidColorBrush(WpfColor.FromRgb(24, 26, 32)),
            CornerRadius = new CornerRadius(12)
        };
        var s = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = WpfHorizontalAlignment.Center };
        s.Children.Add(new TextBlock { Text = "🛡", FontSize = 38, HorizontalAlignment = WpfHorizontalAlignment.Center });
        s.Children.Add(new TextBlock { Text = "屏幕已锁定", FontSize = 17, FontWeight = FontWeights.SemiBold, Foreground = WpfBrushes.White, HorizontalAlignment = WpfHorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 6) });
        s.Children.Add(new TextBlock { Text = "监控内容已隐藏，后台监控继续按授权运行。", FontSize = 12, Foreground = new SolidColorBrush(WpfColor.FromRgb(161, 161, 170)), HorizontalAlignment = WpfHorizontalAlignment.Center });
        shield.Child = s;
        return shield;
    }

    // MARK: - Small UI Factory Helpers

    private Border MakeCardBorder(double marginBottom = 8, bool clickable = false, bool selected = false) => new()
    {
        Background = CardBgBrush,
        BorderBrush = selected ? AccentBrush : CardBorderBrush,
        BorderThickness = new Thickness(selected ? 1.4 : 1),
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(10),
        Margin = new Thickness(0, 0, 0, marginBottom),
        Cursor = clickable ? WpfCursors.Hand : WpfCursors.Arrow
    };

    private Border MakeSubtleBox(double marginBottom = 0) => new()
    {
        Background = SubtleBgBrush,
        BorderBrush = CardBorderBrush,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(8),
        Padding = new Thickness(8),
        Margin = new Thickness(0, 0, 0, marginBottom)
    };

    private Border MakeEmptyCard(string title, string message)
    {
        var card = MakeCardBorder(marginBottom: 0);
        var s = new StackPanel { HorizontalAlignment = WpfHorizontalAlignment.Center, Margin = new Thickness(8, 18, 8, 18) };
        s.Children.Add(new TextBlock { Text = title, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = TextPrimaryBrush, HorizontalAlignment = WpfHorizontalAlignment.Center });
        s.Children.Add(new TextBlock { Text = message, FontSize = 11, Foreground = TextSecondaryBrush, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 6, 0, 0) });
        card.Child = s;
        return card;
    }

    private Border MakeSummaryPill(string text, WpfBrush? accent, double marginLeft = 0) => new()
    {
        Background = CardBgBrush,
        BorderBrush = accent ?? CardBorderBrush,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(11),
        Padding = new Thickness(8, 3, 8, 3),
        Margin = new Thickness(marginLeft, 0, 0, 0),
        Child = new TextBlock { Text = text, FontSize = 10.5, FontWeight = FontWeights.Medium, Foreground = TextPrimaryBrush }
    };

    private Border MakeStatusChip(string text, WpfBrush color) => new()
    {
        Background = SubtleBgBrush,
        BorderBrush = color,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(9),
        Padding = new Thickness(6, 1.5, 6, 1.5),
        VerticalAlignment = VerticalAlignment.Center,
        Child = new TextBlock { Text = $"● {text}", FontSize = 10, FontWeight = FontWeights.SemiBold, Foreground = color }
    };

    private WpfButton MakePillButton(string text, bool active, Action onClick, string? tooltip = null, double marginLeft = 0)
    {
        var btn = new WpfButton
        {
            Content = text,
            FontSize = 11,
            FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = active ? AccentBrush : TextPrimaryBrush,
            Background = active ? SubtleBgBrush : CardBgBrush,
            BorderBrush = active ? AccentBrush : CardBorderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 3.5, 8, 3.5),
            Margin = new Thickness(marginLeft, 0, 0, 0),
            Cursor = WpfCursors.Hand,
            ToolTip = tooltip,
            Template = CreateRoundedButtonTemplate(12)
        };
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private WpfButton MakePrimaryButton(string text, Action onClick)
    {
        var btn = new WpfButton
        {
            Content = text,
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = WpfBrushes.White,
            Background = AccentBrush,
            BorderBrush = AccentBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 4, 10, 4),
            Cursor = WpfCursors.Hand,
            Template = CreateRoundedButtonTemplate(12)
        };
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private WpfButton MakeLinkButton(string text, Action onClick, bool bold = false)
    {
        var btn = new WpfButton
        {
            Content = text,
            FontSize = 11.5,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = bold ? TextPrimaryBrush : AccentBrush,
            Background = WpfBrushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0),
            Cursor = WpfCursors.Hand,
            VerticalAlignment = VerticalAlignment.Center
        };
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private Border MakeSearchTextBox(string currentText, string placeholder, Action<string> onChanged)
    {
        var box = new WpfTextBox
        {
            Text = currentText,
            FontSize = 11.5,
            Foreground = TextPrimaryBrush,
            Background = WpfBrushes.Transparent,
            BorderThickness = new Thickness(0),
            VerticalContentAlignment = VerticalAlignment.Center,
            ToolTip = placeholder
        };
        box.TextChanged += (_, _) => onChanged(box.Text ?? "");
        return new Border
        {
            Background = SubtleBgBrush,
            BorderBrush = CardBorderBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(8, 3, 8, 3),
            Height = 26,
            Child = box
        };
    }

    private UIElement MakeSourceIcon(AgentMonitorSource source, string? iconB64, double size)
    {
        if (!string.IsNullOrWhiteSpace(iconB64))
        {
            if (!_iconCache.TryGetValue(iconB64, out var bmp))
            {
                try
                {
                    byte[] bytes = Convert.FromBase64String(iconB64);
                    bmp = new BitmapImage();
                    using var ms = new MemoryStream(bytes);
                    bmp.BeginInit();
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.StreamSource = ms;
                    bmp.EndInit();
                    bmp.Freeze();
                    if (_iconCache.Count > 64) _iconCache.Clear();
                    _iconCache[iconB64] = bmp;
                }
                catch
                {
                    bmp = null;
                }
            }
            if (bmp != null)
            {
                var img = new WpfImage { Source = bmp, Width = size, Height = size };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                return img;
            }
        }
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(5),
            Background = SubtleBgBrush,
            Child = new TextBlock
            {
                Text = source.Monogram(),
                FontSize = 9.5,
                FontWeight = FontWeights.Bold,
                Foreground = AccentBrush,
                HorizontalAlignment = WpfHorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            }
        };
    }

    private UIElement MakeDot(WpfColor color, int count)
    {
        var sp = new StackPanel { Orientation = WpfOrientation.Horizontal, Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = new SolidColorBrush(color), VerticalAlignment = VerticalAlignment.Center });
        if (count > 1)
            sp.Children.Add(new TextBlock { Text = count.ToString(), FontSize = 9.5, Foreground = TextSecondaryBrush, Margin = new Thickness(2, 0, 0, 0) });
        return sp;
    }

    private WpfBrush PhaseBrush(AgentMonitorPhase phase) => phase switch
    {
        AgentMonitorPhase.WaitingApproval or AgentMonitorPhase.WaitingInput => AttentionBrush,
        AgentMonitorPhase.Running or AgentMonitorPhase.Loaded => AccentBrush,
        AgentMonitorPhase.Completed => SuccessBrush,
        AgentMonitorPhase.Failed => CriticalBrush,
        _ => TextSecondaryBrush
    };

    private static ControlTemplate CreateRoundedButtonTemplate(double radius)
    {
        var template = new ControlTemplate(typeof(WpfButton));
        var borderFactory = new FrameworkElementFactory(typeof(Border));
        borderFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(radius));
        borderFactory.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        borderFactory.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        borderFactory.SetBinding(Border.BorderThicknessProperty, new System.Windows.Data.Binding("BorderThickness") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        borderFactory.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });

        var contentFactory = new FrameworkElementFactory(typeof(ContentPresenter));
        contentFactory.SetValue(ContentPresenter.HorizontalAlignmentProperty, WpfHorizontalAlignment.Center);
        contentFactory.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        borderFactory.AppendChild(contentFactory);

        template.VisualTree = borderFactory;
        return template;
    }
}
