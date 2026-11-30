using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using Forms = System.Windows.Forms;

namespace ChiikawaDesktopWin;

public sealed record PlatformSegment(
    string Id,
    int WindowID,
    string OwnerName,
    double RawWindowMinX,
    double RawWindowMaxX,
    double WindowBottomY,
    double MinX,
    double MaxX,
    double Y,
    bool IsFloor
)
{
    public double Width => MaxX - MinX;
}

/// Queries Windows OS windows via Win32 EnumWindows + DwmGetWindowAttribute(DWMWA_EXTENDED_FRAME_BOUNDS)
/// and converts coordinates into the normalized bottom-left origin defined in spec/physics_and_world.json.
public sealed class WindowTracker
{
    private readonly PhysicsAndWorldSpec.WindowDetectionRulesSpec _rules;
    private readonly double _normalPollIntervalSeconds;
    private readonly double _activePollIntervalSeconds;
    private readonly Stopwatch _stopwatch = Stopwatch.StartNew();
    private double _lastPollTime = -10.0;
    private double _lastMovementTime = -10.0;
    private IntPtr _ownOverlayHwnd = IntPtr.Zero;

    public List<PlatformSegment> CachedPlatforms { get; private set; } = new();
    public bool IsWindowRecentlyMoving => (_stopwatch.Elapsed.TotalSeconds - _lastMovementTime) < 0.8;

    public WindowTracker(PhysicsAndWorldSpec spec)
    {
        _rules = spec.WindowDetectionRules;
        _normalPollIntervalSeconds = spec.CoordinateSystem.WindowPollIntervalSeconds;
        _activePollIntervalSeconds = spec.CoordinateSystem.ActiveWindowPollIntervalSeconds > 0
            ? spec.CoordinateSystem.ActiveWindowPollIntervalSeconds
            : 0.08;
        PollPlatforms(force: true);
    }

    public void SetOwnOverlayHandle(IntPtr hwnd) => _ownOverlayHwnd = hwnd;

    public List<PlatformSegment> PollPlatforms(bool force = false, bool highFrequency = false)
    {
        double now = _stopwatch.Elapsed.TotalSeconds;
        double effectiveInterval = (highFrequency || IsWindowRecentlyMoving) ? _activePollIntervalSeconds : _normalPollIntervalSeconds;
        if (!force && (now - _lastPollTime) < effectiveInterval && CachedPlatforms.Count > 0)
        {
            return CachedPlatforms;
        }
        _lastPollTime = now;

        double vLeft = SystemParameters.VirtualScreenLeft;
        double vTop = SystemParameters.VirtualScreenTop;
        double vWidth = SystemParameters.VirtualScreenWidth;
        double vHeight = SystemParameters.VirtualScreenHeight;
        double vBottom = vTop + vHeight;

        var segments = new List<PlatformSegment>();
        var screens = Forms.Screen.AllScreens;

        // 1. Add a desktop floor segment for EACH connected monitor
        for (int idx = 0; idx < screens.Length; idx++)
        {
            var scr = screens[idx];
            // Forms.Screen is in pixels; the overlay works in DIPs.
            var wa = scr.WorkingArea;
            double localMinX = ScreenCoords.PxToDip(wa.Left) - vLeft;
            double localMaxX = ScreenCoords.PxToDip(wa.Right) - vLeft;
            double localFloorY = Math.Max(0.0, vBottom - ScreenCoords.PxToDip(wa.Bottom));

            segments.Add(new PlatformSegment(
                Id: idx == 0 ? "floor" : $"floor_{idx}",
                WindowID: 0,
                OwnerName: $"Desktop Floor {idx + 1}",
                RawWindowMinX: localMinX,
                RawWindowMaxX: localMaxX,
                WindowBottomY: localFloorY,
                MinX: localMinX,
                MaxX: localMaxX,
                Y: localFloorY,
                IsFloor: true
            ));
        }

        var occludingRects = new List<Rect>();

        EnumWindows((hwnd, _) =>
        {
            if (hwnd == _ownOverlayHwnd || !IsWindowVisible(hwnd) || IsIconic(hwnd))
                return true;

            // Skip cloaked UWP / background shell windows
            if (DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out int cloaked, sizeof(int)) == 0 && cloaked != 0)
                return true;

            int exStyle = GetWindowLong(hwnd, GWL_EXSTYLE);
            if ((exStyle & WS_EX_TOOLWINDOW) != 0)
                return true;

            string title = GetWindowTitle(hwnd);
            if (string.IsNullOrWhiteSpace(title) || title == "Program Manager")
                return true;

            foreach (var ignored in _rules.IgnoredOwnerNames)
            {
                if (title.Contains(ignored, StringComparison.OrdinalIgnoreCase))
                    return true;
            }

            if (!TryGetVisibleWindowRectPx(hwnd, out RECT rawRect))
                return true;

            // Pixels -> DIPs (overlay / physics coordinate space).
            double rectLeft = ScreenCoords.PxToDip(rawRect.Left);
            double rectRight = ScreenCoords.PxToDip(rawRect.Right);
            double rectTop = ScreenCoords.PxToDip(rawRect.Top);
            double rectBottom = ScreenCoords.PxToDip(rawRect.Bottom);

            double winLeft = rectLeft - vLeft;
            double winRight = rectRight - vLeft;
            double winW = winRight - winLeft;
            double winH = rectBottom - rectTop;

            if (winW < _rules.MinWindowWidth || winH < _rules.MinWindowHeight)
                return true;

            double topEdgeY = vBottom - rectTop;
            double bottomEdgeY = vBottom - rectBottom;
            double minX = Math.Max(0.0, winLeft);
            double maxX = Math.Min(vWidth, winRight);

            if (maxX - minX < 48.0)
                return true;

            double floorY = segments[0].Y;
            foreach (var fSeg in segments)
            {
                if (fSeg.IsFloor && ((winLeft + winRight) * 0.5) >= fSeg.MinX && ((winLeft + winRight) * 0.5) <= fSeg.MaxX)
                {
                    floorY = fSeg.Y;
                    break;
                }
            }

            if (topEdgeY >= floorY + 16.0 && topEdgeY <= (vHeight - _rules.MinTopClearanceFromScreenTop))
            {
                int winId = hwnd.ToInt32();
                var baseSeg = new PlatformSegment(
                    Id: $"win_{winId}",
                    WindowID: winId,
                    OwnerName: title,
                    RawWindowMinX: winLeft,
                    RawWindowMaxX: winRight,
                    WindowBottomY: Math.Max(floorY, bottomEdgeY),
                    MinX: minX,
                    MaxX: maxX,
                    Y: topEdgeY,
                    IsFloor: false
                );

                if (_rules.OccludeLowerWindows)
                {
                    segments.AddRange(SliceSegment(baseSeg, occludingRects));
                }
                else
                {
                    segments.Add(baseSeg);
                }
            }

            occludingRects.Add(new Rect(minX, Math.Min(bottomEdgeY, topEdgeY), maxX - minX, Math.Max(1.0, topEdgeY - bottomEdgeY)));
            return true;
        }, IntPtr.Zero);

        if (!SegmentsEqual(segments, CachedPlatforms))
        {
            _lastMovementTime = now;
            CachedPlatforms = segments;
        }
        return CachedPlatforms;
    }

    private static bool SegmentsEqual(List<PlatformSegment> a, List<PlatformSegment> b)
    {
        if (a.Count != b.Count) return false;
        for (int i = 0; i < a.Count; i++)
        {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    /// Visible window frame in (system-DPI) pixels.
    /// DWMWA_EXTENDED_FRAME_BOUNDS excludes the invisible resize borders but is always
    /// reported in *physical* pixels, while GetWindowRect is DPI-virtualized for this
    /// system-aware process. They agree on a single monitor; on mixed-DPI setups they
    /// differ in scale, and then GetWindowRect is the consistent one.
    private static bool TryGetVisibleWindowRectPx(IntPtr hwnd, out RECT rect)
    {
        bool hasWin = GetWindowRect(hwnd, out RECT winRect);
        bool hasDwm = DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, out RECT dwmRect, Marshal.SizeOf<RECT>()) == 0;

        if (hasDwm && hasWin)
        {
            int dw = Math.Abs((winRect.Right - winRect.Left) - (dwmRect.Right - dwmRect.Left));
            int dh = Math.Abs((winRect.Bottom - winRect.Top) - (dwmRect.Bottom - dwmRect.Top));
            int dx = Math.Abs(winRect.Left - dwmRect.Left);
            int dy = Math.Abs(winRect.Top - dwmRect.Top);
            // Same coordinate space: only the invisible borders (a few px) differ.
            rect = (dw <= 40 && dh <= 40 && dx <= 20 && dy <= 20) ? dwmRect : winRect;
            return true;
        }
        if (hasWin) { rect = winRect; return true; }
        if (hasDwm) { rect = dwmRect; return true; }
        rect = default;
        return false;
    }

    private static List<PlatformSegment> SliceSegment(PlatformSegment segment, List<Rect> occluders)
    {
        var intervals = new List<(double A, double B)> { (segment.MinX, segment.MaxX) };

        foreach (var rect in occluders)
        {
            if (segment.Y >= rect.Top - 2.0 && segment.Y <= rect.Bottom + 2.0)
            {
                double occMinX = rect.Left;
                double occMaxX = rect.Right;
                var next = new List<(double A, double B)>();

                foreach (var (a, b) in intervals)
                {
                    if (occMaxX <= a || occMinX >= b)
                    {
                        next.Add((a, b));
                    }
                    else
                    {
                        if (occMinX > a) next.Add((a, occMinX));
                        if (occMaxX < b) next.Add((occMaxX, b));
                    }
                }
                intervals = next;
                if (intervals.Count == 0) break;
            }
        }

        var result = new List<PlatformSegment>();
        for (int i = 0; i < intervals.Count; i++)
        {
            double width = intervals[i].B - intervals[i].A;
            if (width < 48.0) continue;
            result.Add(segment with
            {
                Id = i == 0 ? segment.Id : $"{segment.Id}_{i}",
                MinX = intervals[i].A,
                MaxX = intervals[i].B
            });
        }
        return result;
    }

    private static string GetWindowTitle(IntPtr hwnd)
    {
        int len = GetWindowTextLength(hwnd);
        if (len <= 0) return "";
        var sb = new StringBuilder(len + 1);
        GetWindowText(hwnd, sb, sb.Capacity);
        return sb.ToString();
    }

    #region Win32 P/Invoke

    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TOOLWINDOW = 0x00000080;
    private const int DWMWA_EXTENDED_FRAME_BOUNDS = 9;
    private const int DWMWA_CLOAKED = 14;

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

    #endregion
}
