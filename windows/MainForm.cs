using System;
using System.Drawing;
using System.IO;
using System.Text.Json;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Aetheric;

public sealed class MainForm : Form
{
    private readonly WebView2 _webView;

    public MainForm()
    {
        Text = "Aetheric";
        ClientSize = new Size(960, 620);
        MinimumSize = new Size(640, 420);
        BackColor = Color.FromArgb(9, 9, 11);

        _webView = new WebView2
        {
            Dock = DockStyle.Fill,
            DefaultBackgroundColor = Color.FromArgb(9, 9, 11),
        };
        Controls.Add(_webView);

        Load += OnFormLoad;
    }

    private async void OnFormLoad(object? sender, EventArgs e)
    {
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
                    "<html><body style='background:#09090b;color:#f4f4f5;font-family:sans-serif;padding:24px'>" +
                    "<h3>Aetheric WebView2</h3>" +
                    "<p>Build the Next.js site in <code>windows/web</code> (<code>npm run build</code>) or set <code>AETHERIC_DEV_URL</code>.</p>" +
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
            if (type == "ready")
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
