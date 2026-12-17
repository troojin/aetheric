using System;
using System.Drawing;
using System.IO;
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
        ClientSize = new Size(980, 520);
        MinimumSize = new Size(980, 520);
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
            await _webView.EnsureCoreWebView2Async();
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
        string baseOut = Path.Combine(AppContext.BaseDirectory, "web", "out");
        if (Directory.Exists(baseOut))
        {
            return baseOut;
        }

        string devOut = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "web", "out"));
        if (Directory.Exists(devOut))
        {
            return devOut;
        }

        return null;
    }
}
