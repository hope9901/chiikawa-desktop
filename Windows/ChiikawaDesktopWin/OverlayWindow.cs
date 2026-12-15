using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace ChiikawaDesktopWin;

public sealed class OverlayWindow : Window
{
    private readonly SpecBundle _specBundle;
    private readonly WindowTracker _windowTracker;
    private readonly PhysicsWorld _physicsWorld;
    private readonly SpriteAssetRepository _spriteRepository;
    private readonly OverlayCanvas _canvas;

    private readonly DispatcherTimer _timer;
    private readonly Stopwatch _uptime = Stopwatch.StartNew();
    private double _lastUpdateTimestamp;

    private IntPtr _hwnd = IntPtr.Zero;
    private bool _isClickThrough = true;
    private bool _isMenuOpen;
    private bool _shownRestBalloon;
    private CharacterEntity? _grabbedCharacter;
    private Forms.NotifyIcon? _trayIcon;
    private System.Drawing.Icon? _customTrayIcon;
    private AgentBridgeServer? _agentBridge;
    private readonly Dictionary<Guid, int> _lastVisualFingerprints = new();

    public List<CharacterEntity> Characters { get; } = new();
    public bool WanderingEnabled { get; private set; } = true;
    public double CurrentScale { get; private set; } = 1.0;
    public bool IsAgentConnected { get; private set; }
    public BitmapSource? MiniDockIcon { get; private set; }
    public bool IsMiniDockHovered { get; private set; }
    private bool? _songFeatureUserOverride;

    public Rect MiniDockRect
    {
        get
        {
            var wa = Forms.Screen.PrimaryScreen?.WorkingArea ?? new System.Drawing.Rectangle(0, 0, 1280, 720);
            double vLeft = Left;
            double vBottom = Top + Height;
            double workRight = ScreenCoords.PxToDip(wa.Right) - vLeft;
            double workBottomY = Math.Max(0.0, vBottom - ScreenCoords.PxToDip(wa.Bottom));
            const double size = 48.0;
            const double margin = 16.0;
            return new Rect(workRight - size - margin, workBottomY + margin, size, size);
        }
    }

    public bool IsSongFeatureEnabled
    {
        get
        {
            if (_songFeatureUserOverride.HasValue) return _songFeatureUserOverride.Value;
            var cfg = _specBundle.CharacterFSM.AgentIntegration;
            if (IsAgentConnected) return cfg?.SongEnabledWhenAgentConnected ?? false;
            return cfg?.SongEnabledByDefault ?? true;
        }
    }

    public OverlayWindow(SpecBundle specBundle)
    {
        _specBundle = specBundle;
        _windowTracker = new WindowTracker(specBundle.PhysicsAndWorld);
        _physicsWorld = new PhysicsWorld(specBundle.PhysicsAndWorld);
        _spriteRepository = new SpriteAssetRepository(specBundle.CharacterFSM, specBundle.ProjectRootDirectory);

        Title = "ChiikawaDesktop";
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;

        Left = SystemParameters.VirtualScreenLeft;
        Top = SystemParameters.VirtualScreenTop;
        Width = SystemParameters.VirtualScreenWidth;
        Height = SystemParameters.VirtualScreenHeight;

        MiniDockIcon = LoadMiniDockIcon();
        _canvas = new OverlayCanvas(this, _spriteRepository);
        Content = _canvas;

        Loaded += OnLoaded;
        Closing += (_, _) =>
        {
            _agentBridge?.Dispose();
            _trayIcon?.Dispose();
            _customTrayIcon?.Dispose();
        };

        _lastUpdateTimestamp = _uptime.Elapsed.TotalSeconds;
        _timer = new DispatcherTimer(DispatcherPriority.Render)
        {
            Interval = TimeSpan.FromSeconds(1.0 / 30.0)
        };
        _timer.Tick += (_, _) => StepSimulation();
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        DiagnosticsLog.Write("Startup", new[] { "Overlay window loaded." });
        _hwnd = new WindowInteropHelper(this).Handle;
        _windowTracker.SetOwnOverlayHandle(_hwnd);

        // Configure WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW
        int exStyle = GetWindowLong(_hwnd, GWL_EXSTYLE);
        SetWindowLong(_hwnd, GWL_EXSTYLE, exStyle | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW);
        _isClickThrough = true;

        SetupSystemTray();

        var range = _specBundle.PhysicsAndWorld.CharacterDimensions.ScaleRange;
        double startupScale = UserPreferencesStore.Shared.DefaultStartupScale(range.Default);
        SetScaleForAll(startupScale);

        var fallbackChars = _specBundle.PhysicsAndWorld.PopulationLimits.InitialSpawnCharacters;
        foreach (var id in UserPreferencesStore.Shared.DefaultStartupCharacters(fallbackChars))
        {
            SpawnCharacter(id);
        }

        _timer.Start();
        StartAgentBridge();
        AgentIntegrationInstaller.Shared.AutoConfigureOnStartup();

        DiagnosticsLog.Write("Display", DiagnosticsLog.DescribeDisplay(this));
        DiagnosticsLog.Write("World at startup", DiagnosticsLog.DescribeWorld(_windowTracker.PollPlatforms(force: true), Characters));

        // Snapshot again once characters have fallen to the floor.
        var snapshot = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        snapshot.Tick += (_, _) =>
        {
            snapshot.Stop();
            DiagnosticsLog.Write("World after 5s", DiagnosticsLog.DescribeWorld(_windowTracker.CachedPlatforms, Characters));
        };
        snapshot.Start();
    }

    public bool IsCharacterActive(string id) => Characters.Any(c => c.Profile.Id == id);

    public bool SpawnCharacter(string id)
    {
        var limits = _specBundle.PhysicsAndWorld.PopulationLimits;
        if (Characters.Count >= limits.MaxConcurrentCharacters) return false;
        if (!limits.AllowDuplicateCharacters && IsCharacterActive(id)) return false;

        var profile = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault(c => c.Id == id);
        if (profile == null) return false;

        var rng = new Random();
        double margin = 140.0;
        double startX = margin + rng.NextDouble() * Math.Max(20.0, Width - margin * 2.0);
        double startY = Height - 140.0;

        var entity = new CharacterEntity(profile, _specBundle.CharacterFSM, _physicsWorld, startX, startY, CurrentScale)
        {
            SongFeatureEnabled = IsSongFeatureEnabled
        };
        Characters.Add(entity);
        IsMiniDockHovered = false;
        UpdateClickThroughState();
        _canvas.InvalidateVisual();
        return true;
    }

    public void RemoveCharacter(string id)
    {
        int before = Characters.Count;
        AudioAssetPlayer.Shared.StopSong(id);
        Characters.RemoveAll(c => c.Profile.Id == id);
        _lastVisualFingerprints.Clear();
        UpdateClickThroughState();
        _canvas.InvalidateVisual();

        if (before > 0 && Characters.Count == 0 && !_shownRestBalloon)
        {
            _shownRestBalloon = true;
            _trayIcon?.ShowBalloonTip(
                3500,
                "치이카와 데스크톱",
                "모든 캐릭터가 휴식 중이에요. 우측 하단 아이콘이나 트레이 아이콘을 클릭해 다시 소환할 수 있어요!",
                Forms.ToolTipIcon.Info);
        }
    }

    public void ToggleCharacter(string id)
    {
        if (IsCharacterActive(id)) RemoveCharacter(id);
        else SpawnCharacter(id);
    }

    public void ToggleSongFeatureByUser()
    {
        _songFeatureUserOverride = !IsSongFeatureEnabled;
        ApplySongFeatureStateToCharacters();
    }

    private void MarkAgentConnected()
    {
        bool wasConnected = IsAgentConnected;
        IsAgentConnected = true;
        if (!wasConnected)
        {
            ApplySongFeatureStateToCharacters();
        }
    }

    private void ApplySongFeatureStateToCharacters()
    {
        bool enabled = IsSongFeatureEnabled;
        foreach (var ch in Characters)
        {
            ch.SongFeatureEnabled = enabled;
            if (!enabled) ch.StopSongAndMotion();
            _lastVisualFingerprints.Remove(ch.InstanceID);
        }
        _canvas.InvalidateVisual();
    }

    private void StartAgentBridge()
    {
        var cfg = _specBundle.CharacterFSM.AgentIntegration;
        if (cfg == null || !cfg.Enabled) return;

        _agentBridge = new AgentBridgeServer(
            cfg.Port,
            payload => Dispatcher.Invoke(() => HandleAgentEvent(payload.Tool, payload.State, payload.Message, payload.Character)),
            () => Dispatcher.Invoke(GetAgentStatusSnapshot),
            () => Dispatcher.Invoke(WakeIfResting));
        _agentBridge.Start();
    }

    private Dictionary<string, object?> WakeIfResting()
    {
        if (Characters.Count > 0)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = true,
                ["wokeUp"] = false,
                ["activeCount"] = Characters.Count
            };
        }

        var fallbackChars = _specBundle.PhysicsAndWorld.PopulationLimits.InitialSpawnCharacters;
        foreach (var id in UserPreferencesStore.Shared.DefaultStartupCharacters(fallbackChars))
        {
            SpawnCharacter(id);
        }
        if (Characters.Count == 0)
        {
            string fallbackId = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault()?.Id ?? "hachiware";
            SpawnCharacter(fallbackId);
        }

        return new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["wokeUp"] = Characters.Count > 0,
            ["activeCount"] = Characters.Count
        };
    }

    private string? ResolveCharacterId(string? tool, string? explicitCharacter)
    {
        if (!string.IsNullOrWhiteSpace(explicitCharacter))
        {
            string exp = explicitCharacter.Trim().ToLowerInvariant();
            if (_specBundle.CharacterFSM.DefaultCharacters.Any(c => c.Id == exp)) return exp;
        }
        var mapping = _specBundle.CharacterFSM.AgentIntegration?.ToolCharacterMapping;
        string normalizedTool = string.IsNullOrWhiteSpace(tool) ? "default" : tool.Trim().ToLowerInvariant();
        string fallback = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault()?.Id ?? "hachiware";
        string selected = UserPreferencesStore.Shared.MappedCharacterId(normalizedTool, mapping, fallback);
        if (selected == "none") return null;
        if (_specBundle.CharacterFSM.DefaultCharacters.Any(c => c.Id == selected)) return selected;
        return fallback;
    }

    private Dictionary<string, object?> HandleAgentEvent(string? tool, string state, string? message, string? explicitCharacter)
    {
        MarkAgentConnected();
        string normalized = state.Trim().ToLowerInvariant();
        if (normalized is "connect" or "connected" or "ping")
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = true,
                ["agentConnected"] = IsAgentConnected,
                ["songFeatureEnabled"] = IsSongFeatureEnabled
            };
        }
        AgentEventKind? kind = normalized switch
        {
            "working" or "work" or "busy" or "running" or "thinking" or "work_active" => AgentEventKind.Working,
            "complete" or "completed" or "done" or "success" or "work_complete" => AgentEventKind.Complete,
            "wait" or "waiting" or "permission" or "input" or "work_wait" => AgentEventKind.Wait,
            "limit" or "token_limit" or "rate_limit" or "quota" or "warning" or "error" or "work_limit" => AgentEventKind.Limit,
            "clear" or "idle" or "reset" or "stop" => AgentEventKind.Clear,
            _ => null
        };

        if (kind == null)
        {
            return new Dictionary<string, object?> { ["ok"] = false, ["error"] = $"Unsupported state: {state}" };
        }

        string? targetId = ResolveCharacterId(tool, explicitCharacter);
        if (targetId == null)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = true,
                ["tool"] = tool ?? "default",
                ["applied"] = false,
                ["reason"] = "Tool is mapped to none"
            };
        }
        bool summonedNow = false;
        if (!IsCharacterActive(targetId))
        {
            bool autoSummon = _specBundle.CharacterFSM.AgentIntegration?.AutoSummonMappedCharacter ?? true;
            if (kind != AgentEventKind.Clear && autoSummon)
            {
                summonedNow = SpawnCharacter(targetId);
            }
        }

        var entity = Characters.FirstOrDefault(c => c.Profile.Id == targetId);
        if (entity == null)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = true,
                ["character"] = targetId,
                ["applied"] = false,
                ["reason"] = "Character not active"
            };
        }

        entity.ApplyAgentEvent(kind.Value, message);
        _lastVisualFingerprints.Remove(entity.InstanceID);
        _canvas.InvalidateVisual();

        return new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["tool"] = tool ?? "default",
            ["character"] = targetId,
            ["state"] = entity.State.ToString(),
            ["autoSummoned"] = summonedNow
        };
    }

    private Dictionary<string, object?> GetAgentStatusSnapshot()
    {
        var active = Characters.Select(c => new Dictionary<string, object?>
        {
            ["id"] = c.Profile.Id,
            ["displayName"] = c.Profile.DisplayName,
            ["state"] = c.State.ToString(),
            ["speech"] = c.ActiveSpeechText ?? ""
        }).ToList();

        var baseMapping = _specBundle.CharacterFSM.AgentIntegration?.ToolCharacterMapping;
        string fallbackId = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault()?.Id ?? "hachiware";
        var tools = GetConfigurableTools();
        var effectiveMapping = new Dictionary<string, string>();
        foreach (var t in tools)
        {
            effectiveMapping[t.Id] = UserPreferencesStore.Shared.MappedCharacterId(t.Id, baseMapping, fallbackId);
        }

        return new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["agentConnected"] = IsAgentConnected,
            ["songFeatureEnabled"] = IsSongFeatureEnabled,
            ["activeCharacters"] = active,
            ["toolCharacterMapping"] = effectiveMapping
        };
    }

    private List<CharacterFSMSpec.ConfigurableToolSpec> GetConfigurableTools()
    {
        var configured = _specBundle.CharacterFSM.AgentIntegration?.ConfigurableTools;
        if (configured != null && configured.Count > 0) return configured;
        return new List<CharacterFSMSpec.ConfigurableToolSpec>
        {
            new() { Id = "claude", DisplayName = "Claude Code" },
            new() { Id = "chatgpt", DisplayName = "ChatGPT" },
            new() { Id = "antigravity", DisplayName = "Antigravity" }
        };
    }

    public void SetScaleForAll(double scale)
    {
        var range = _specBundle.PhysicsAndWorld.CharacterDimensions.ScaleRange;
        double span = range.Max - range.Min;
        if (span > 0)
        {
            double frac = (scale - range.Min) / span;
            foreach (var detent in range.DetentFractions)
            {
                if (Math.Abs(frac - detent) <= range.DetentSnapRadiusFraction)
                {
                    scale = range.Min + detent * span;
                    break;
                }
            }
        }

        CurrentScale = Math.Clamp(scale, range.Min, range.Max);
        foreach (var c in Characters) c.ScaleFactor = CurrentScale;
        _canvas.InvalidateVisual();
    }

    private void StepSimulation()
    {
        double now = _uptime.Elapsed.TotalSeconds;
        double dt = Math.Clamp(now - _lastUpdateTimestamp, 0.001, 0.05);
        _lastUpdateTimestamp = now;

        bool needsFastPoll = _grabbedCharacter != null ||
            Characters.Any(c => c.IsHighFrequencyState || c.State == CharacterStateID.CLIMB_WALL);
        var platforms = _windowTracker.PollPlatforms(force: false, highFrequency: needsFastPoll);
        bool skipUnchanged = _specBundle.Architecture.ResourceOptimizationPolicy.SkipRedrawWhenVisualUnchanged;
        bool anyVisualChanged = false;

        foreach (var c in Characters)
        {
            c.Update(dt, platforms, WanderingEnabled);
            int fp = c.ComputeVisualFingerprint();
            if (!skipUnchanged || !_lastVisualFingerprints.TryGetValue(c.InstanceID, out int prevFp) || prevFp != fp)
            {
                _lastVisualFingerprints[c.InstanceID] = fp;
                anyVisualChanged = true;
            }
        }

        UpdateClickThroughState();
        if (anyVisualChanged || _grabbedCharacter != null)
        {
            _canvas.InvalidateVisual();
        }

        // Adaptive frame rate from spec/physics_and_world.json
        var coord = _specBundle.PhysicsAndWorld.CoordinateSystem;
        double targetInterval = (_grabbedCharacter != null || _windowTracker.IsWindowRecentlyMoving || Characters.Any(c => c.IsHighFrequencyState))
            ? 1.0 / coord.ActiveFrameRate
            : (Characters.All(c => c.State == CharacterStateID.IDLE)
                ? 1.0 / coord.IdleFrameRate
                : 1.0 / coord.NormalFrameRate);

        if (Math.Abs(_timer.Interval.TotalSeconds - targetInterval) > 0.004)
        {
            _timer.Interval = TimeSpan.FromSeconds(targetInterval);
        }
    }

    private Point GetMouseBottomLeftPoint()
    {
        GetCursorPos(out POINT pt);
        // Use WPF PointFromScreen on the canvas so multi-monitor offsets and per-monitor DPI match canvas mouse events 1:1
        if (PresentationSource.FromVisual(_canvas) != null)
        {
            Point localTopDown = _canvas.PointFromScreen(new Point(pt.X, pt.Y));
            return new Point(localTopDown.X, _canvas.ActualHeight > 0 ? _canvas.ActualHeight - localTopDown.Y : Height - localTopDown.Y);
        }
        double dpi = GetDpiForWindow(_hwnd) / 96.0;
        if (dpi <= 0) dpi = 1.0;
        double x = (pt.X / dpi) - Left;
        double yFromTop = (pt.Y / dpi) - Top;
        return new Point(x, Height - yFromTop);
    }

    private void UpdateClickThroughState()
    {
        if (_hwnd == IntPtr.Zero) return;

        bool shouldIgnore;
        if (_grabbedCharacter != null || _isMenuOpen)
        {
            shouldIgnore = false;
        }
        else
        {
            Point mousePt = GetMouseBottomLeftPoint();
            bool hoveringDock = Characters.Count == 0 && MiniDockRect.Contains(mousePt);
            if (hoveringDock != IsMiniDockHovered)
            {
                IsMiniDockHovered = hoveringDock;
                _canvas.InvalidateVisual();
            }
            bool hovering = Characters.Any(c => c.HitboxRect.Contains(mousePt)) || hoveringDock;
            shouldIgnore = !hovering;
        }

        if (shouldIgnore != _isClickThrough)
        {
            int exStyle = GetWindowLong(_hwnd, GWL_EXSTYLE);
            if (shouldIgnore)
                SetWindowLong(_hwnd, GWL_EXSTYLE, exStyle | WS_EX_TRANSPARENT);
            else
                SetWindowLong(_hwnd, GWL_EXSTYLE, exStyle & ~WS_EX_TRANSPARENT);
            _isClickThrough = shouldIgnore;
        }
    }

    public bool HandleCanvasMouseDown(Point bottomLeftPt)
    {
        if (Characters.Count == 0 && MiniDockRect.Contains(bottomLeftPt))
        {
            OpenContextMenu(null);
            return false;
        }
        var target = Characters.AsEnumerable().Reverse().FirstOrDefault(c => c.HitboxRect.Contains(bottomLeftPt));
        if (target != null)
        {
            _grabbedCharacter = target;
            target.HandleMouseDown(bottomLeftPt);
            UpdateClickThroughState();
            return true;
        }
        return false;
    }

    public void HandleCanvasMouseMove(Point bottomLeftPt)
    {
        _grabbedCharacter?.HandleMouseDragged(bottomLeftPt, 1.0 / 60.0);
    }

    public void HandleCanvasMouseUp(Point bottomLeftPt)
    {
        if (_grabbedCharacter != null)
        {
            var target = _grabbedCharacter;
            bool wasDragged = target.State == CharacterStateID.DRAGGED_STRUGGLE;
            _grabbedCharacter = null;
            target.HandleMouseUp(bottomLeftPt);
            UpdateClickThroughState();

            bool openOnClick = _specBundle.CharacterFSM.AgentIntegration?.OpenLinkedAppOnCharacterClick ?? true;
            if (!wasDragged && openOnClick)
            {
                var baseMap = _specBundle.CharacterFSM.AgentIntegration?.ToolCharacterMapping;
                string fallbackId = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault()?.Id ?? "hachiware";
                var toolIds = GetConfigurableTools().Select(t => t.Id);
                string? linkedTool = UserPreferencesStore.Shared.LinkedToolIdForCharacter(
                    target.Profile.Id, toolIds, baseMap, fallbackId);
                if (!string.IsNullOrEmpty(linkedTool))
                {
                    AgentAppLauncher.OpenApp(linkedTool);
                }
            }
        }
    }

    public void HandleCanvasMouseCancel()
    {
        if (_grabbedCharacter != null)
        {
            var target = _grabbedCharacter;
            _grabbedCharacter = null;
            target.HandleMouseCancel();
            UpdateClickThroughState();
        }
    }

    public void HandleCanvasRightClick(Point bottomLeftPt)
    {
        if (Characters.Count == 0 && MiniDockRect.Contains(bottomLeftPt))
        {
            OpenContextMenu(null);
            return;
        }
        var target = Characters.AsEnumerable().Reverse().FirstOrDefault(c => c.HitboxRect.Contains(bottomLeftPt));
        if (target == null) return;
        OpenContextMenu(target);
    }

    private System.Drawing.Icon LoadTrayIcon()
    {
        string[] candidates =
        {
            Path.Combine(_specBundle.ProjectRootDirectory, "assets", "app-icon.ico"),
            Path.Combine(AppContext.BaseDirectory, "assets", "app-icon.ico")
        };
        foreach (var path in candidates)
        {
            try
            {
                if (File.Exists(path))
                {
                    _customTrayIcon = new System.Drawing.Icon(path);
                    return _customTrayIcon;
                }
            }
            catch { }
        }
        try
        {
            string? exePath = Environment.ProcessPath;
            if (!string.IsNullOrEmpty(exePath))
            {
                var assoc = System.Drawing.Icon.ExtractAssociatedIcon(exePath);
                if (assoc != null)
                {
                    _customTrayIcon = assoc;
                    return assoc;
                }
            }
        }
        catch { }
        return System.Drawing.SystemIcons.Application;
    }

    private BitmapSource? LoadMiniDockIcon()
    {
        string[] candidates =
        {
            Path.Combine(_specBundle.ProjectRootDirectory, "assets", "app-icon.png"),
            Path.Combine(AppContext.BaseDirectory, "assets", "app-icon.png")
        };
        foreach (var path in candidates)
        {
            try
            {
                if (!File.Exists(path)) continue;
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.UriSource = new Uri(path, UriKind.Absolute);
                bmp.EndInit();
                bmp.Freeze();
                return bmp;
            }
            catch { }
        }
        return null;
    }

    private void SetupSystemTray()
    {
        _trayIcon = new Forms.NotifyIcon
        {
            Text = "치이카와 데스크톱 (클릭하여 메뉴 열기)",
            Icon = LoadTrayIcon(),
            Visible = true
        };
        _trayIcon.MouseUp += (_, args) =>
        {
            if (args.Button is Forms.MouseButtons.Left or Forms.MouseButtons.Right)
            {
                Dispatcher.BeginInvoke(() => OpenContextMenu(null));
            }
        };
    }

    private void OpenContextMenu(CharacterEntity? clickedCharacter)
    {
        var menu = new ContextMenu();
        int maxCount = _specBundle.PhysicsAndWorld.PopulationLimits.MaxConcurrentCharacters;

        menu.Items.Add(new MenuItem
        {
            Header = $"🐾 현재 캐릭터: {Characters.Count} / {maxCount}명",
            IsEnabled = false
        });
        menu.Items.Add(new Separator());

        foreach (var profile in _specBundle.CharacterFSM.DefaultCharacters)
        {
            bool active = IsCharacterActive(profile.Id);
            string actionWord = active ? "휴식" : "소환";
            var item = new MenuItem
            {
                Header = $"{profile.DisplayName} {actionWord}",
                IsChecked = active,
                IsCheckable = true
            };
            string pid = profile.Id;
            item.Click += (_, _) => ToggleCharacter(pid);
            menu.Items.Add(item);
        }

        menu.Items.Add(new Separator());

        var wanderItem = new MenuItem
        {
            Header = WanderingEnabled ? "자율 돌아다니기: 켜짐" : "자율 돌아다니기: 꺼짐",
            IsChecked = WanderingEnabled
        };
        wanderItem.Click += (_, _) => WanderingEnabled = !WanderingEnabled;
        menu.Items.Add(wanderItem);

        string songSuffix = IsAgentConnected ? " (AI 연결됨)" : "";
        var songItem = new MenuItem
        {
            Header = (IsSongFeatureEnabled ? "노래 기능: 켜짐" : "노래 기능: 꺼짐") + songSuffix,
            IsChecked = IsSongFeatureEnabled
        };
        songItem.Click += (_, _) => ToggleSongFeatureByUser();
        menu.Items.Add(songItem);

        // AI model <-> character mapping submenu (1:1 exclusive mapping)
        var mappingRoot = new MenuItem { Header = "AI 모델 ↔ 캐릭터 연결 설정" };
        var baseMap = _specBundle.CharacterFSM.AgentIntegration?.ToolCharacterMapping;
        string defaultFallbackId = _specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault()?.Id ?? "hachiware";
        var allTools = GetConfigurableTools();
        var allToolIds = allTools.Select(t => t.Id).ToList();

        var ownerByCharacter = new Dictionary<string, string>();
        foreach (var t in allTools)
        {
            string cid = UserPreferencesStore.Shared.MappedCharacterId(t.Id, baseMap, defaultFallbackId);
            if (cid != "none") ownerByCharacter[cid] = t.DisplayName;
        }

        foreach (var toolSpec in allTools)
        {
            string currentId = UserPreferencesStore.Shared.MappedCharacterId(toolSpec.Id, baseMap, defaultFallbackId);
            string currentLabel = currentId == "none"
                ? "연결 안 함"
                : (_specBundle.CharacterFSM.DefaultCharacters.FirstOrDefault(c => c.Id == currentId)?.DisplayName ?? currentId);
            var toolMenu = new MenuItem { Header = $"{toolSpec.DisplayName} → {currentLabel}" };
            string tid = toolSpec.Id;
            foreach (var profile in _specBundle.CharacterFSM.DefaultCharacters)
            {
                string cid = profile.Id;
                string? otherOwner = (currentId != cid && ownerByCharacter.TryGetValue(cid, out var owner)) ? owner : null;
                string label = otherOwner != null ? $"{profile.DisplayName} ({otherOwner} 연결 중)" : profile.DisplayName;
                var cItem = new MenuItem
                {
                    Header = label,
                    IsChecked = currentId == cid,
                    IsCheckable = true
                };
                cItem.Click += (_, _) => UserPreferencesStore.Shared.SetMappedCharacterId(tid, cid, allToolIds, baseMap, defaultFallbackId);
                toolMenu.Items.Add(cItem);
            }
            toolMenu.Items.Add(new Separator());
            var noneItem = new MenuItem
            {
                Header = "연결 안 함 (None)",
                IsChecked = currentId == "none",
                IsCheckable = true
            };
            noneItem.Click += (_, _) => UserPreferencesStore.Shared.SetMappedCharacterId(tid, "none", allToolIds, baseMap, defaultFallbackId);
            toolMenu.Items.Add(noneItem);
            mappingRoot.Items.Add(toolMenu);
        }
        menu.Items.Add(mappingRoot);

        // AI tool auto-connect submenu
        var connectRoot = new MenuItem { Header = "AI 툴 자동 연결 설정" };
        bool claudeOn = AgentIntegrationInstaller.Shared.IsClaudeHooksInstalled();
        var claudeConnectItem = new MenuItem
        {
            Header = claudeOn ? "Claude Code 연결됨" : "Claude Code 자동 연결하기",
            IsChecked = claudeOn,
            IsCheckable = true
        };
        claudeConnectItem.Click += (_, _) => AgentIntegrationInstaller.Shared.ToggleClaudeHooks();
        connectRoot.Items.Add(claudeConnectItem);

        bool agyOn = AgentIntegrationInstaller.Shared.IsAntigravityHooksInstalled();
        var agyConnectItem = new MenuItem
        {
            Header = agyOn ? "Antigravity 연결됨" : "Antigravity 자동 연결하기",
            IsChecked = agyOn,
            IsCheckable = true
        };
        agyConnectItem.Click += (_, _) => AgentIntegrationInstaller.Shared.ToggleAntigravityHooks();
        connectRoot.Items.Add(agyConnectItem);

        bool codexOn = AgentIntegrationInstaller.Shared.IsCodexHooksInstalled();
        var codexConnectItem = new MenuItem
        {
            Header = codexOn ? "ChatGPT (Codex) 연결됨" : "ChatGPT (Codex) 자동 연결하기",
            IsChecked = codexOn,
            IsCheckable = true
        };
        codexConnectItem.Click += (_, _) => AgentIntegrationInstaller.Shared.ToggleCodexHooks();
        connectRoot.Items.Add(codexConnectItem);

        connectRoot.Items.Add(new Separator());
        var gptFolderItem = new MenuItem { Header = "ChatGPT 확장프로그램 폴더 열기" };
        gptFolderItem.Click += (_, _) => AgentIntegrationInstaller.Shared.OpenChatGPTExtensionFolder();
        connectRoot.Items.Add(gptFolderItem);

        menu.Items.Add(connectRoot);

        // Scale slider with 1/4, 2/4, 3/4 magnetic detents and 5 tier labels
        var range = _specBundle.PhysicsAndWorld.CharacterDimensions.ScaleRange;
        string FormatScaleTier(double val)
        {
            double span = range.Max - range.Min;
            double frac = span > 0 ? Math.Clamp((val - range.Min) / span, 0.0, 1.0) : 0.5;
            var labels = range.TierLabels.Count == 5
                ? range.TierLabels
                : new List<string> { "아주 작게", "작게", "보통", "크게", "아주 크게" };
            int idx = Math.Clamp((int)Math.Round(frac * 4.0), 0, 4);
            return $"캐릭터 크기: {labels[idx]}";
        }

        var sliderPanel = new StackPanel { Width = 200, Margin = new Thickness(8, 4, 8, 4) };
        var sliderLabel = new TextBlock
        {
            Text = FormatScaleTier(CurrentScale),
            Margin = new Thickness(0, 0, 0, 4)
        };
        var slider = new Slider
        {
            Minimum = range.Min,
            Maximum = range.Max,
            Value = CurrentScale,
            TickPlacement = System.Windows.Controls.Primitives.TickPlacement.BottomRight,
            TickFrequency = (range.Max - range.Min) / 4.0,
            IsSnapToTickEnabled = false
        };
        slider.ValueChanged += (_, args) =>
        {
            SetScaleForAll(args.NewValue);
            if (Math.Abs(slider.Value - CurrentScale) > 0.001)
                slider.Value = CurrentScale;
            sliderLabel.Text = FormatScaleTier(CurrentScale);
        };
        sliderPanel.Children.Add(sliderLabel);
        sliderPanel.Children.Add(slider);
        menu.Items.Add(sliderPanel);

        menu.Items.Add(new Separator());

        if (clickedCharacter != null)
        {
            var restThis = new MenuItem { Header = $"{clickedCharacter.Profile.DisplayName} 휴식" };
            restThis.Click += (_, _) => RemoveCharacter(clickedCharacter.Profile.Id);
            menu.Items.Add(restThis);
        }

        // Default Startup Configuration submenu (multi-select startup characters + default scale)
        var defaultSubmenu = new MenuItem { Header = "기본 시작 설정 (캐릭터 / 크기)" };
        var fallbackChars = _specBundle.PhysicsAndWorld.PopulationLimits.InitialSpawnCharacters;
        var orderedIds = _specBundle.CharacterFSM.DefaultCharacters.Select(c => c.Id).ToList();

        defaultSubmenu.Items.Add(new MenuItem { Header = "시작 시 기본 소환 캐릭터 (복수 선택 가능)", IsEnabled = false });
        foreach (var profile in _specBundle.CharacterFSM.DefaultCharacters)
        {
            bool selected = UserPreferencesStore.Shared.IsStartupCharacterSelected(profile.Id, fallbackChars);
            var cItem = new MenuItem
            {
                Header = profile.DisplayName,
                IsChecked = selected,
                IsCheckable = true
            };
            string pid = profile.Id;
            cItem.Click += (_, _) => UserPreferencesStore.Shared.ToggleStartupCharacter(pid, fallbackChars, orderedIds);
            defaultSubmenu.Items.Add(cItem);
        }

        defaultSubmenu.Items.Add(new Separator());
        defaultSubmenu.Items.Add(new MenuItem { Header = "시작 시 기본 캐릭터 크기", IsEnabled = false });

        double savedDefaultScale = UserPreferencesStore.Shared.DefaultStartupScale(range.Default);
        var tierLabels = range.TierLabels.Count == 5
            ? range.TierLabels
            : new List<string> { "아주 작게", "작게", "보통", "크게", "아주 크게" };
        double span = range.Max - range.Min;

        for (int i = 0; i < 5; i++)
        {
            double tierScale = range.Min + (i * 0.25) * span;
            var sItem = new MenuItem
            {
                Header = tierLabels[i],
                IsChecked = Math.Abs(savedDefaultScale - tierScale) < 0.03
            };
            double targetScale = tierScale;
            sItem.Click += (_, _) =>
            {
                UserPreferencesStore.Shared.SetDefaultStartupScale(targetScale);
                SetScaleForAll(targetScale);
            };
            defaultSubmenu.Items.Add(sItem);
        }
        menu.Items.Add(defaultSubmenu);

        var loginItem = new MenuItem
        {
            Header = "시작프로그램 등록 (로그인 시 자동 실행)",
            IsChecked = LaunchAtLoginManager.Shared.IsEnabled,
            IsCheckable = true
        };
        loginItem.Click += (_, _) => LaunchAtLoginManager.Shared.Toggle();
        menu.Items.Add(loginItem);

        menu.Items.Add(new Separator());

        var quitItem = new MenuItem { Header = "종료 (Quit)" };
        quitItem.Click += (_, _) => Application.Current.Shutdown();
        menu.Items.Add(quitItem);

        menu.Placement = System.Windows.Controls.Primitives.PlacementMode.MousePoint;
        menu.StaysOpen = false;
        _isMenuOpen = true;
        UpdateClickThroughState();
        menu.Closed += (_, _) =>
        {
            _isMenuOpen = false;
            UpdateClickThroughState();
        };
        if (_hwnd != IntPtr.Zero) SetForegroundWindow(_hwnd);
        Activate();
        menu.IsOpen = true;
    }

    #region Win32 P/Invoke

    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_LAYERED = 0x00080000;
    private const int WS_EX_TRANSPARENT = 0x00000020;
    private const int WS_EX_TOOLWINDOW = 0x00000080;

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X, Y; }

    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);

    #endregion
}

public sealed class OverlayCanvas : FrameworkElement
{
    private readonly OverlayWindow _window;
    private readonly SpriteAssetRepository _sprites;

    public OverlayCanvas(OverlayWindow window, SpriteAssetRepository sprites)
    {
        _window = window;
        _sprites = sprites;
        IsHitTestVisible = true;

        MouseLeftButtonDown += (_, e) =>
        {
            var pos = e.GetPosition(this);
            double h = ActualHeight > 0 ? ActualHeight : _window.Height;
            if (_window.HandleCanvasMouseDown(new Point(pos.X, h - pos.Y)))
            {
                CaptureMouse();
                e.Handled = true;
            }
        };
        MouseMove += (_, e) =>
        {
            var pos = e.GetPosition(this);
            double h = ActualHeight > 0 ? ActualHeight : _window.Height;
            _window.HandleCanvasMouseMove(new Point(pos.X, h - pos.Y));
        };
        MouseLeftButtonUp += (_, e) =>
        {
            var pos = e.GetPosition(this);
            double h = ActualHeight > 0 ? ActualHeight : _window.Height;
            _window.HandleCanvasMouseUp(new Point(pos.X, h - pos.Y));
            if (IsMouseCaptured) ReleaseMouseCapture();
            e.Handled = true;
        };
        LostMouseCapture += (_, _) =>
        {
            _window.HandleCanvasMouseCancel();
        };
        MouseRightButtonDown += (_, e) =>
        {
            var pos = e.GetPosition(this);
            double h = ActualHeight > 0 ? ActualHeight : _window.Height;
            _window.HandleCanvasRightClick(new Point(pos.X, h - pos.Y));
            e.Handled = true;
        };
    }

    protected override HitTestResult HitTestCore(PointHitTestParameters hitTestParameters)
    {
        // Ensure transparent regions inside the canvas still deliver mouse events whenever WS_EX_TRANSPARENT is disabled
        return new PointHitTestResult(this, hitTestParameters.HitPoint);
    }

    protected override void OnRender(DrawingContext dc)
    {
        double screenH = _window.Height;

        if (_window.Characters.Count == 0)
        {
            DrawMiniDock(dc, screenH);
            return;
        }

        foreach (var c in _window.Characters)
        {
            double w = c.Width;
            double h = c.Height;
            double topDownFeetY = screenH - c.Y;

            var frame = _sprites.GetFrame(c.Profile.Id, c.State, c.StateElapsed, c.AnimPhase);
            if (frame != null)
            {
                double renderScale = c.SpriteRenderScale;
                double spriteW = w * renderScale;
                double spriteH = h * renderScale * frame.PixelHeight / Math.Max(1.0, frame.PixelWidth);
                dc.PushTransform(new TranslateTransform(c.X, topDownFeetY));
                dc.PushTransform(new ScaleTransform(c.FacingRight ? 1.0 : -1.0, 1.0));
                dc.DrawImage(frame, new Rect(-spriteW * 0.5, -spriteH, spriteW, spriteH));
                dc.Pop();
                dc.Pop();

                if (!string.IsNullOrEmpty(c.ActiveSpeechText))
                {
                    DrawSpeechBubble(dc, c.ActiveSpeechText!, c.X, topDownFeetY - spriteH - 8.0);
                }
            }
            else
            {
                // Fallback vector circle character
                var brush = (SolidColorBrush)new BrushConverter().ConvertFromString(c.Profile.PrimaryColorHex)!;
                var pen = new Pen(Brushes.DarkSlateGray, 2.5);
                dc.DrawEllipse(brush, pen, new Point(c.X, topDownFeetY - h * 0.45), w * 0.38, h * 0.35);

                if (!string.IsNullOrEmpty(c.ActiveSpeechText))
                {
                    DrawSpeechBubble(dc, c.ActiveSpeechText!, c.X, topDownFeetY - h - 8.0);
                }
            }
        }
    }

    private static void DrawSpeechBubble(DrawingContext dc, string text, double centerX, double bottomY)
    {
        var ft = new FormattedText(
            text,
            CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            new Typeface("Malgun Gothic"),
            12.0,
            Brushes.Black,
            1.25);

        double padX = 10.0, padY = 5.0;
        double bw = ft.Width + padX * 2.0;
        double bh = ft.Height + padY * 2.0;
        var rect = new Rect(centerX - bw * 0.5, bottomY - bh, bw, bh);

        dc.DrawRoundedRectangle(Brushes.White, new Pen(Brushes.DimGray, 1.5), rect, 10, 10);
        dc.DrawText(ft, new Point(rect.Left + padX, rect.Top + padY));
    }

    private void DrawMiniDock(DrawingContext dc, double screenH)
    {
        Rect dock = _window.MiniDockRect;
        double top = screenH - (dock.Y + dock.Height);
        var center = new Point(dock.X + dock.Width * 0.5, top + dock.Height * 0.5);
        double radius = dock.Width * 0.5;

        byte alpha = _window.IsMiniDockHovered ? (byte)245 : (byte)215;
        var bg = new SolidColorBrush(Color.FromArgb(alpha, 255, 253, 249));
        var borderColor = _window.IsMiniDockHovered
            ? Color.FromRgb(74, 144, 217)
            : Color.FromRgb(108, 166, 205);
        dc.DrawEllipse(bg, new Pen(new SolidColorBrush(borderColor), _window.IsMiniDockHovered ? 2.5 : 2.0), center, radius, radius);

        if (_window.MiniDockIcon != null)
        {
            double iconSize = dock.Width * 0.72;
            dc.DrawImage(_window.MiniDockIcon, new Rect(center.X - iconSize * 0.5, center.Y - iconSize * 0.5, iconSize, iconSize));
        }
        else
        {
            var fallbackText = new FormattedText(
                "🐾",
                CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                new Typeface("Segoe UI Emoji"),
                20.0,
                Brushes.DarkSlateGray,
                1.25);
            dc.DrawText(fallbackText, new Point(center.X - fallbackText.Width * 0.5, center.Y - fallbackText.Height * 0.5));
        }

        var badgeText = new FormattedText(
            "소환",
            CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            new Typeface("Malgun Gothic"),
            9.5,
            Brushes.White,
            1.25);
        double pw = badgeText.Width + 10.0;
        double ph = badgeText.Height + 2.0;
        var pillRect = new Rect(center.X - pw * 0.5, top + dock.Height - ph + 4.0, pw, ph);
        dc.DrawRoundedRectangle(new SolidColorBrush(borderColor), null, pillRect, 7, 7);
        dc.DrawText(badgeText, new Point(pillRect.Left + 5.0, pillRect.Top + 1.0));
    }
}
