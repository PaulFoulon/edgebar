// OpenTabletDriver output mode "EdgeBar: Edge below the Mac".
//
// The EdgeBar app ("Dock at the bottom of the Mac" option, DockPont.swift) parks the Edge in a corner of the
// macOS arrangement so the Dock stays at the bottom of the main display, while the Edge is physically placed BELOW it. A
// tablet driver maps the tablet to the macOS arrangement: the Edge would end up at the bottom right of the
// tablet. This mode maps to the REAL arrangement instead:
//   1. pen position → proportion (u, v) of the tablet area chosen in OpenTabletDriver;
//   2. (u, v) → point in the bounding box of the real arrangement (Edge below the main display), clamped to the nearest display;
//   3. point on the real Edge → same point on the parked Edge; never in the Edge's bottom strip (the Dock would move there).
// The arrangement is read from ~/Library/Application Support/EdgeBar/disposition-stylet.json, written by the app on
// every change. Without this file, or with the option off, the mode behaves like the original "Absolute Mode".
using System;
using System.IO;
using System.Linq;
using System.Numerics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using OpenTabletDriver.Plugin;
using OpenTabletDriver.Plugin.Attributes;
using OpenTabletDriver.Plugin.DependencyInjection;
using OpenTabletDriver.Plugin.Output;
using OpenTabletDriver.Plugin.Platform.Pointer;
using OpenTabletDriver.Plugin.Tablet;

namespace EdgeBar.OTD
{
    [PluginName("EdgeBar: Edge below the Mac")]
    public class EdgeSousLeMac : AbsoluteOutputMode
    {
        [Resolved]
        public override IAbsolutePointer Pointer { set; get; } = null!;

        protected override IAbsolutePositionReport Transform(IAbsolutePositionReport report)
        {
            var d = Disposition.Lire();
            var tablette = Tablet;
            var zone = Input;
            if (d == null || !d.Actif || d.EcransReels.Length == 0 || tablette == null || zone == null)
                return Panoramique(base.Transform(report)!);   // behavior of the original absolute mode

            // 1. Proportion of the tablet area (millimeters, rotation around the area's center)
            var dig = tablette.Properties.Specifications.Digitizer;
            var mm = new Vector2(report.Position.X * dig.Width / dig.MaxX, report.Position.Y * dig.Height / dig.MaxY);
            var rel = mm - zone.Position;
            if (zone.Rotation != 0)
                rel = Vector2.Transform(rel, Matrix3x2.CreateRotation(-zone.Rotation * MathF.PI / 180f));
            var u = Math.Clamp(rel.X / zone.Width + 0.5f, 0f, 1f);
            var v = Math.Clamp(rel.Y / zone.Height + 0.5f, 0f, 1f);

            // 2. Point in the real arrangement, inside a display
            var cadre = Rect.Union(d.EcransReels);
            var r = DansUnEcran(new Vector2(cadre.X + u * cadre.W, cadre.Y + v * cadre.H), d.EcransReels);

            // 3. Real Edge → parked Edge; not in the bottom strip
            var q = r;
            if (d.EdgeReel is { } reel && d.EdgeRange is { } range && reel.Contient(r))
            {
                // Slight resistance, like a display edge with a trackpad: in a strip just below the display above
                // (BandeDock, ≈ 8 mm of tablet), the pointer sticks to the bottom of that display, to make the
                // hidden Dock appear; without it, that bottom is only a 0.12 mm line on the tablet.
                // The Edge keeps its full height: its area on the tablet is compressed accordingly.
                var y = r.Y - reel.Y;
                var dessus = d.EcransReels.FirstOrDefault(e => MathF.Abs(e.Y + e.H - reel.Y) < 0.5f && r.X >= e.X && r.X < e.X + e.W);
                // Fast gesture: the pen skips the strip in one or two reports. So when coming from above, the pointer
                // also stays stuck for at least DureeDock seconds (unless it clearly dives past PlongeeDock of the Edge's height),
                // long enough for the hidden Dock to appear.
                var colle = y < d.BandeDock
                    || (y < reel.H * d.PlongeeDock && ((venaitDuDessus && colleDepuis == null)
                                           || (colleDepuis is { } t && (DateTime.UtcNow - t).TotalSeconds < d.DureeDock)));
                if (colle && dessus.W > 0)
                {
                    if (colleDepuis == null && venaitDuDessus) colleDepuis = DateTime.UtcNow;
                    venaitDuDessus = true;
                    report.Position = new Vector2(r.X, dessus.Y + dessus.H - 1) + Decalage(d);
                    return Panoramique(report);
                }
                colleDepuis = null;
                y = y < d.BandeDock ? 0 : (y - d.BandeDock) * reel.H / (reel.H - d.BandeDock);
                q = new Vector2(range.X + (r.X - reel.X), range.Y + y);
                q.Y = MathF.Min(q.Y, range.Y + range.H - d.BandeBas - 1);
            }

            venaitDuDessus = !(d.EdgeReel is { } er && er.Contient(r));
            if (!venaitDuDessus) colleDepuis = null;

            // OpenTabletDriver's macOS pointer subtracts an offset (position of the first display in its "virtual
            // screen") to get macOS coordinates: add it here.
            report.Position = q + Decalage(d);
            return Panoramique(report);
        }

        /// Pan/scroll like Wacom: "Scroll" button held AND tip down (PointeBinding) → the pointer
        /// stays where the tip touched down and the content follows the tip. Button held while hovering: the pointer moves
        /// normally, nothing scrolls (scrolling while hovering does not behave like Wacom).
        public static volatile bool Defilement;
        public static volatile bool PointePosee;
        private Vector2? ancre, precedent;
        private Vector2 reste;

        private IAbsolutePositionReport Panoramique(IAbsolutePositionReport report)
        {
            var p = report.Position;
            if (!(Defilement && PointePosee)) { ancre = null; precedent = p; return report; }
            if (ancre == null) { ancre = precedent ?? p; precedent = p; reste = default; report.Position = ancre.Value; return report; }
            var dlt = p - precedent!.Value + reste;
            precedent = p;
            int dx = (int)dlt.X, dy = (int)dlt.Y;
            reste = new Vector2(dlt.X - dx, dlt.Y - dy);
            // On macOS, OpenTabletDriver inverts the sign (MacOSVirtualMouse): -dy makes the content follow the tip.
            if (Pointer is IMouseScrollHandler defil)
            {
                if (dy != 0) defil.ScrollVertically(-dy);
                if (dx != 0) defil.ScrollHorizontally(-dx);
            }
            report.Position = ancre.Value;
            return report;
        }

        private static Vector2 DansUnEcran(Vector2 p, Rect[] ecrans)
        {
            if (ecrans.Any(e => e.Contient(p))) return p;
            return ecrans
                .Select(e => new Vector2(Math.Clamp(p.X, e.X, e.X + e.W - 1), Math.Clamp(p.Y, e.Y, e.Y + e.H - 1)))
                .OrderBy(c => Vector2.Distance(c, p))
                .First();
        }

        private DateTime? colleDepuis;
        private bool venaitDuDessus;

        private FieldInfo? champDecalage;
        private bool champCherche;

        /// Offset of OpenTabletDriver's pointer (MacOSAbsolutePointer._offset, computed when it starts). Otherwise,
        /// the one it would compute with the current arrangement: the main display minus the corner of the displays' bounding box.
        private Vector2 Decalage(Disposition d)
        {
            if (!champCherche)
            {
                champCherche = true;
                for (var t = Pointer?.GetType(); t != null && champDecalage == null; t = t.BaseType)
                    champDecalage = t.GetField("_offset", BindingFlags.Instance | BindingFlags.NonPublic);
            }
            if (champDecalage?.GetValue(Pointer) is Vector2 v) return v;
            var cadre = Rect.Union(d.EcransActuels);
            return new Vector2(-cadre.X, -cadre.Y);
        }
    }

    /// Equivalent of Wacom's "Pan/Scroll" for a pen button: while held, the pen scrolls.
    [PluginName("EdgeBar: Scroll (like Wacom)")]
    public class DefilementBinding : IStateBinding
    {
        public void Press(TabletReference tablet, IDeviceReport report) => EdgeSousLeMac.Defilement = true;
        public void Release(TabletReference tablet, IDeviceReport report) => EdgeSousLeMac.Defilement = false;
    }

    /// Pen tip: left click (like the original "Tip" on macOS), except while panning ("Scroll"
    /// button held) where touching down with the tip scrolls without clicking, like Wacom.
    [PluginName("EdgeBar: Pen tip (click, pan)")]
    public class PointeBinding : IStateBinding
    {
        [Resolved] public IMouseButtonHandler? Souris { set; get; }
        private bool clicEnCours;

        public void Press(TabletReference tablet, IDeviceReport report)
        {
            EdgeSousLeMac.PointePosee = true;
            if (EdgeSousLeMac.Defilement) return;
            Souris?.MouseDown(MouseButton.Left);
            clicEnCours = true;
        }

        public void Release(TabletReference tablet, IDeviceReport report)
        {
            EdgeSousLeMac.PointePosee = false;
            if (!clicEnCours) return;
            Souris?.MouseUp(MouseButton.Left);
            clicEnCours = false;
        }
    }

    /// ExpressKey or Touch Ring center button: notifies the EdgeBar app (Darwin notification), which
    /// applies the Wacom setting of the frontmost application (WacomTouches.swift). Key 1 to 8: ExpressKeys;
    /// 9: Touch Ring center button.
    [PluginName("EdgeBar: Wacom key")]
    public class ToucheWacomBinding : IStateBinding
    {
        [Property("Touche")] public int Touche { set; get; } = 1;
        public void Press(TabletReference tablet, IDeviceReport report) => Notification.Poster($"local.edgebar.wacom.touche.{Touche}.appui");
        public void Release(TabletReference tablet, IDeviceReport report) => Notification.Poster($"local.edgebar.wacom.touche.{Touche}.relache");
        public override string ToString() => $"EdgeBar: Wacom key {Touche}";
    }

    /// Touch Ring rotation (one step per press): notifies the app, which applies the current Wacom Touch Ring mode.
    [PluginName("EdgeBar: Wacom Touch Ring")]
    public class BagueWacomBinding : IStateBinding
    {
        [Property("Sens")] public string Sens { set; get; } = "horaire";
        public void Press(TabletReference tablet, IDeviceReport report) => Notification.Poster($"local.edgebar.wacom.bague.{Sens}");
        public void Release(TabletReference tablet, IDeviceReport report) { }
        public override string ToString() => $"EdgeBar: Wacom Touch Ring ({Sens})";
    }

    internal static class Notification
    {
        [DllImport("/usr/lib/libSystem.dylib")]
        private static extern uint notify_post(string name);
        public static void Poster(string nom) => notify_post(nom);
    }

    internal readonly record struct Rect(float X, float Y, float W, float H)
    {
        public bool Contient(Vector2 p) => p.X >= X && p.X < X + W && p.Y >= Y && p.Y < Y + H;
        public static Rect Depuis(JsonElement e) =>
            new((float)e[0].GetDouble(), (float)e[1].GetDouble(), (float)e[2].GetDouble(), (float)e[3].GetDouble());
        public static Rect Union(Rect[] r)
        {
            if (r.Length == 0) return default;
            float x0 = r.Min(a => a.X), y0 = r.Min(a => a.Y), x1 = r.Max(a => a.X + a.W), y1 = r.Max(a => a.Y + a.H);
            return new Rect(x0, y0, x1 - x0, y1 - y0);
        }
    }

    internal sealed class Disposition
    {
        public bool Actif;
        public Rect[] EcransActuels = Array.Empty<Rect>(), EcransReels = Array.Empty<Rect>();
        public Rect? EdgeReel, EdgeRange;
        public float BandeBas = 8;
        public float BandeDock = 30;
        public double DureeDock = 0.35;
        public float PlongeeDock = 0.5f;

        private static readonly string Chemin = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            "Library/Application Support/EdgeBar/disposition-stylet.json");
        private static Disposition? cache;
        private static DateTime lu = DateTime.MinValue, verifie = DateTime.MinValue;

        /// Reloaded when the file changes (checked at most every 0.25 s).
        public static Disposition? Lire()
        {
            var now = DateTime.UtcNow;
            if ((now - verifie).TotalMilliseconds < 250) return cache;
            verifie = now;
            try
            {
                var m = File.GetLastWriteTimeUtc(Chemin);
                if (!File.Exists(Chemin)) { cache = null; return null; }
                if (m == lu && cache != null) return cache;
                using var doc = JsonDocument.Parse(File.ReadAllText(Chemin));
                var r = doc.RootElement;
                var d = new Disposition
                {
                    Actif = r.TryGetProperty("actif", out var a) && a.GetBoolean(),
                    EcransActuels = Tableau(r, "ecransActuels"),
                    EcransReels = Tableau(r, "ecransReels"),
                    EdgeReel = r.TryGetProperty("edgeReel", out var er) ? Rect.Depuis(er) : null,
                    EdgeRange = r.TryGetProperty("edgeRange", out var eg) ? Rect.Depuis(eg) : null,
                    BandeBas = r.TryGetProperty("bandeBas", out var b) ? (float)b.GetDouble() : 8,
                    BandeDock = r.TryGetProperty("bandeDock", out var bd) ? (float)bd.GetDouble() : 30,
                    DureeDock = r.TryGetProperty("dureeDock", out var dd) ? dd.GetDouble() : 0.35,
                    PlongeeDock = r.TryGetProperty("plongeeDock", out var pd) ? (float)pd.GetDouble() : 0.5f,
                };
                cache = d; lu = m;
            }
            catch { /* file being written: keep the previous arrangement */ }
            return cache;
        }

        private static Rect[] Tableau(JsonElement r, string nom) =>
            r.TryGetProperty(nom, out var t) ? t.EnumerateArray().Select(Rect.Depuis).ToArray() : Array.Empty<Rect>();
    }
}
