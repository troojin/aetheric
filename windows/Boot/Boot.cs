using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Loader;
using System.Security.Cryptography;
using System.Text.Json;

namespace AethericBoot;

static class Boot
{
    const string Cdn = "https://cdn.troojin.com/";
    const string VersionUrl = "https://cdn.troojin.com/aetheric/version.json";

    [STAThread]
    static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Aetheric");
        string apps = Path.Combine(root, "app");
        Directory.CreateDirectory(apps);

        string? dev = Environment.GetEnvironmentVariable("AETHERIC_APP_DIR");
        string? dir = !string.IsNullOrWhiteSpace(dev) ? dev : null;

        if (dir is null)
        {
            using var splash = new Splash();
            splash.Show();
            splash.Pump();
            try
            {
                Update(root, apps, splash);
            }
            catch (Exception e)
            {
                Log(root, e.ToString());
            }
            dir = Installed(root, apps);
            splash.Close();
        }

        if (dir is null || !File.Exists(Path.Combine(dir, "Aetheric.dll")))
        {
            MessageBox.Show("Aetheric couldn't download its files. Check your connection and try again.", "Aetheric", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }

        Run(dir);
    }

    static string? Installed(string root, string apps)
    {
        string cur = Path.Combine(root, "current.txt");
        if (!File.Exists(cur)) return null;
        string v = File.ReadAllText(cur).Trim();
        string d = Path.Combine(apps, v);
        return v.Length > 0 && Directory.Exists(d) ? d : null;
    }

    static void Update(string root, string apps, Splash ui)
    {
        string? url = Environment.GetEnvironmentVariable("AETHERIC_UPDATE_URL");
        if (string.IsNullOrWhiteSpace(url)) url = VersionUrl;
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(8) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("AethericBoot/1");

        ui.Set("Checking for updates", 0);
        string json = http.GetStringAsync(url + (url.Contains('?') ? "&" : "?") + "t=" + DateTime.UtcNow.Ticks).GetAwaiter().GetResult();
        using var doc = JsonDocument.Parse(json);
        var r = doc.RootElement;
        string ver = r.GetProperty("version").GetString() ?? "";
        string? rel = r.TryGetProperty("files", out var f) && f.TryGetProperty("windowsApp", out var w) ? w.GetString() : null;
        string? sha = r.TryGetProperty("sha256", out var h) && h.TryGetProperty("windowsApp", out var hw) ? hw.GetString() : null;
        if (ver.Length == 0 || string.IsNullOrEmpty(rel) || string.IsNullOrEmpty(sha)) return;
        if (ver.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || ver.Contains("..")) return;

        string key = ver + "-" + sha[..Math.Min(8, sha.Length)].ToLowerInvariant();
        string target = Path.Combine(apps, key);
        if (Directory.Exists(target) && File.Exists(Path.Combine(target, "Aetheric.dll")))
        {
            File.WriteAllText(Path.Combine(root, "current.txt"), key);
            return;
        }

        string baseUrl = url.StartsWith("http://127.0.0.1") || url.StartsWith("http://localhost") ? url[..(url.LastIndexOf('/') + 1)] : Cdn;
        string zip = Path.Combine(root, "update.zip");
        using (var http2 = new HttpClient { Timeout = TimeSpan.FromMinutes(5) })
        using (var resp = http2.GetAsync(baseUrl + rel, HttpCompletionOption.ResponseHeadersRead).GetAwaiter().GetResult())
        {
            resp.EnsureSuccessStatusCode();
            long total = resp.Content.Headers.ContentLength ?? 0;
            using var src = resp.Content.ReadAsStream();
            using var dst = File.Create(zip);
            var buf = new byte[81920];
            long got = 0;
            int n;
            while ((n = src.Read(buf, 0, buf.Length)) > 0)
            {
                dst.Write(buf, 0, n);
                got += n;
                if (total > 0) ui.Set("Downloading update", (int)(got * 90 / total));
            }
        }

        ui.Set("Verifying", 92);
        string got256;
        using (var fs = File.OpenRead(zip)) got256 = Convert.ToHexString(SHA256.HashData(fs));
        if (!got256.Equals(sha, StringComparison.OrdinalIgnoreCase))
        {
            File.Delete(zip);
            throw new InvalidDataException("update hash mismatch");
        }

        ui.Set("Installing", 95);
        string tmp = target + ".tmp";
        if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        Directory.CreateDirectory(tmp);
        string full = Path.GetFullPath(tmp) + Path.DirectorySeparatorChar;
        using (var za = ZipFile.OpenRead(zip))
        {
            foreach (var e in za.Entries)
            {
                string name = e.FullName.Replace('\\', '/');
                string p = Path.GetFullPath(Path.Combine(tmp, name));
                if (!p.StartsWith(full, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("bad entry");
                if (name.EndsWith('/')) { Directory.CreateDirectory(p); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(p)!);
                e.ExtractToFile(p, true);
            }
        }
        File.Delete(zip);
        if (!File.Exists(Path.Combine(tmp, "Aetheric.dll"))) throw new InvalidDataException("payload missing app");
        Directory.Move(tmp, target);
        File.WriteAllText(Path.Combine(root, "current.txt"), key);
        ui.Set("Ready", 100);

        foreach (var old in Directory.GetDirectories(apps))
        {
            string n = Path.GetFileName(old);
            if (n != key) try { Directory.Delete(old, true); } catch { }
        }
    }

    static void Log(string root, string m)
    {
        try { File.AppendAllText(Path.Combine(root, "boot.log"), DateTime.Now + " " + m + Environment.NewLine); } catch { }
    }

    static void Run(string dir)
    {
        AssemblyLoadContext.Default.Resolving += (ctx, name) =>
        {
            string p = Path.Combine(dir, name.Name + ".dll");
            return File.Exists(p) ? ctx.LoadFromAssemblyPath(p) : null;
        };
        AssemblyLoadContext.Default.ResolvingUnmanagedDll += (asm, name) =>
        {
            foreach (var p in new[] { Path.Combine(dir, name), Path.Combine(dir, name + ".dll") })
                if (File.Exists(p)) return NativeLibrary.Load(p);
            return IntPtr.Zero;
        };
        var app = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(dir, "Aetheric.dll"));
        var main = app.GetType("Aetheric.Program")?.GetMethod("Start", BindingFlags.Public | BindingFlags.Static);
        main?.Invoke(null, null);
    }
}

sealed class Splash : Form
{
    readonly Label label = new() { ForeColor = Color.FromArgb(200, 200, 205), AutoSize = false, TextAlign = ContentAlignment.MiddleCenter, Font = new Font("Segoe UI", 9.5f) };
    readonly Panel bar = new() { BackColor = Color.White, Height = 2 };
    readonly Panel track = new() { BackColor = Color.FromArgb(40, 40, 44), Height = 2 };

    public Splash()
    {
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(300, 120);
        BackColor = Color.FromArgb(8, 8, 8);
        ShowInTaskbar = true;
        Text = "Aetheric";
        var title = new Label { Text = "Aetheric", ForeColor = Color.White, Font = new Font("Segoe UI Semibold", 16f), AutoSize = false, TextAlign = ContentAlignment.MiddleCenter, Bounds = new Rectangle(0, 22, 300, 36) };
        label.Bounds = new Rectangle(0, 62, 300, 22);
        track.Bounds = new Rectangle(40, 98, 220, 2);
        bar.Bounds = new Rectangle(40, 98, 0, 2);
        Controls.AddRange(new Control[] { title, label, track, bar });
        bar.BringToFront();
        label.Text = "Starting";
    }

    public void Set(string text, int pct)
    {
        label.Text = text;
        bar.Width = Math.Clamp(pct, 0, 100) * 220 / 100;
        Pump();
    }

    public void Pump() => Application.DoEvents();
}
