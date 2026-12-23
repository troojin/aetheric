using System;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Aetheric;

public sealed class MainForm : Form
{
    private const int WM_NCLBUTTONDOWN = 0xA1;
    private const int HTCAPTION = 0x2;
    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    private const int DWMWCP_ROUND = 2;

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    private readonly WebView2 _webView;

    public MainForm()
    {
        Text = "Aetheric";
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.None;
        ClientSize = new Size(980, 780);
        MinimumSize = new Size(980, 780);
        BackColor = Color.FromArgb(4, 4, 4);

        _webView = new WebView2
        {
            Dock = DockStyle.Fill,
            DefaultBackgroundColor = Color.FromArgb(4, 4, 4),
        };
        Controls.Add(_webView);

        Load += OnFormLoad;
        Resize += (_, _) => ApplyRoundedCorners();
    }

    private void ApplyRoundedCorners()
    {
        if (WindowState == FormWindowState.Maximized)
        {
            Region = null;
            return;
        }

        int pref = DWMWCP_ROUND;
        try
        {
            DwmSetWindowAttribute(Handle, DWMWA_WINDOW_CORNER_PREFERENCE, ref pref, sizeof(int));
        }
        catch
        {
        }

        IntPtr rgn = CreateRoundRectRgn(0, 0, Width + 1, Height + 1, 20, 20);
        if (rgn != IntPtr.Zero)
        {
            Region = Region.FromHrgn(rgn);
            DeleteObject(rgn);
        }
    }

    private async void OnFormLoad(object? sender, EventArgs e)
    {
        ApplyRoundedCorners();
        try
        {
            string data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Aetheric", "WebView2");
            Directory.CreateDirectory(data);
            CoreWebView2Environment env = await CoreWebView2Environment.CreateAsync(null, data);
            await _webView.EnsureCoreWebView2Async(env);
            _webView.CoreWebView2.Settings.AreDefaultContextMenusEnabled = false;
            _webView.CoreWebView2.WebMessageReceived += OnWebMessageReceived;

            string? devUrl = Environment.GetEnvironmentVariable("AETHERIC_DEV_URL");
            if (!string.IsNullOrWhiteSpace(devUrl))
            {
                _webView.CoreWebView2.Navigate(devUrl);
                return;
            }

            string? webOutDir = ResolveWebOutDirectory();
            if (webOutDir is not null)
            {
                _webView.CoreWebView2.SetVirtualHostNameToFolderMapping(
                    "aetheric.local",
                    webOutDir,
                    CoreWebView2HostResourceAccessKind.Allow
                );
                _webView.CoreWebView2.Navigate("https://aetheric.local/index.html");
            }
            else
            {
                _webView.NavigateToString(
                    "<html><body style='background:#040404;color:#f4f4f5;font-family:sans-serif;padding:24px'>" +
                    "<h3>Aetheric WebView2</h3>" +
                    "<p>Build the Next.js site in <code>windows/web</code> or set <code>AETHERIC_DEV_URL</code>.</p>" +
                    "</body></html>"
                );
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "WebView2 Initialization Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    private static System.Collections.Generic.List<(string id, string dir, string src)> FindVersions()
    {
        var res = new System.Collections.Generic.List<(string, string, string)>();
        string la = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        var roots = new[] { (Path.Combine(la, "Roblox", "Versions"), "Roblox"), (Path.Combine(la, "Bloxstrap", "Versions"), "Bloxstrap"), (Path.Combine(la, "Fishstrap", "Versions"), "Fishstrap"), (Path.Combine(pf, "Roblox", "Versions"), "Roblox") };
        foreach (var (root, src) in roots)
        {
            if (!Directory.Exists(root)) continue;
            foreach (string d in Directory.GetDirectories(root, "version-*"))
            {
                if (File.Exists(Path.Combine(d, "RobloxPlayerBeta.exe"))) res.Add((Path.GetFileName(d), d, src));
            }
        }
        return res;
    }

    private async System.Threading.Tasks.Task SendVersions()
    {
        string? current = null;
        try
        {
            using var http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromSeconds(6) };
            string json = await http.GetStringAsync("https://cdn.troojin.com/aetheric/version.json?t=" + DateTime.UtcNow.Ticks);
            using var d = JsonDocument.Parse(json);
            if (d.RootElement.TryGetProperty("roblox", out var r) && r.TryGetProperty("version", out var v)) current = v.GetString();
        }
        catch
        {
        }
        var list = FindVersions().Select(v => new { id = v.id, src = v.src, date = Directory.GetLastWriteTime(v.dir).ToString("o") }).ToList();
        BeginInvoke(() => _webView.CoreWebView2.PostWebMessageAsJson(JsonSerializer.Serialize(new { versions = list, current })));
    }

    private void OnWebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            using JsonDocument doc = JsonDocument.Parse(e.WebMessageAsJson);
            if (!doc.RootElement.TryGetProperty("type", out JsonElement typeEl))
            {
                return;
            }

            string? type = typeEl.GetString();
            if (type == "window:drag")
            {
                ReleaseCapture();
                SendMessage(Handle, WM_NCLBUTTONDOWN, HTCAPTION, 0);
            }
            else if (type == "window:minimize")
            {
                WindowState = FormWindowState.Minimized;
            }
            else if (type == "window:close")
            {
                Close();
            }
            else if (type == "openUrl")
            {
                string? url = doc.RootElement.TryGetProperty("url", out JsonElement uEl) ? uEl.GetString() : null;
                if (Uri.TryCreate(url, UriKind.Absolute, out Uri? uri) && uri.Scheme == Uri.UriSchemeHttps)
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
                }
            }
            else if (type == "window:topmost")
            {
                TopMost = doc.RootElement.TryGetProperty("value", out JsonElement vEl) && vEl.ValueKind == JsonValueKind.True;
            }
            else if (type == "clients")
            {
                var list = new System.Collections.Generic.List<object>();
                foreach (var pr in System.Diagnostics.Process.GetProcessesByName("RobloxPlayerBeta"))
                {
                    try
                    {
                        list.Add(new { pid = pr.Id, title = pr.MainWindowTitle, started = pr.StartTime.ToString("o"), mem = pr.WorkingSet64 / 1048576 });
                    }
                    catch
                    {
                    }
                    finally
                    {
                        pr.Dispose();
                    }
                }
                _webView.CoreWebView2.PostWebMessageAsJson(JsonSerializer.Serialize(new { clients = list }));
            }
            else if (type == "versions")
            {
                _ = SendVersions();
            }
            else if (type == "launch")
            {
                string? id = doc.RootElement.TryGetProperty("id", out JsonElement idEl) ? idEl.GetString() : null;
                string? exe = FindVersions().Where(v => v.id == id).Select(v => Path.Combine(v.dir, "RobloxPlayerBeta.exe")).FirstOrDefault();
                if (exe != null)
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(exe) { WorkingDirectory = Path.GetDirectoryName(exe)!, UseShellExecute = true });
                }
            }
            else if (type == "ready")
            {
                string reply = JsonSerializer.Serialize(new { status = "Connected to C# WebView2 host" });
                _webView.CoreWebView2.PostWebMessageAsJson(reply);
            }
            else if (type == "execute")
            {
                string source = doc.RootElement.TryGetProperty("source", out JsonElement srcEl)
                    ? srcEl.GetString() ?? string.Empty
                    : string.Empty;
                string reply = JsonSerializer.Serialize(new
                {
                    status = $"Host received script ({source.Length} chars)"
                });
                _webView.CoreWebView2.PostWebMessageAsJson(reply);
            }
        }
        catch
        {
        }
    }

    private static string? ResolveWebOutDirectory()
    {
        string here = Path.GetDirectoryName(typeof(MainForm).Assembly.Location) ?? AppContext.BaseDirectory;
        string baseOut = Path.Combine(here, "web", "out");
        if (Directory.Exists(baseOut))
        {
            return baseOut;
        }

        string devOut = Path.GetFullPath(Path.Combine(here, "..", "..", "..", "web", "out"));
        if (Directory.Exists(devOut))
        {
            return devOut;
        }

        return null;
    }
}
