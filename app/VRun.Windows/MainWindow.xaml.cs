using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using Microsoft.Web.WebView2.Core;

namespace VRun;

public partial class MainWindow : Window
{
    private const string Host = "vrun.local";
    private const string Page = "https://" + Host + "/index.html";
    private static readonly string Data = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VRun");
    private static readonly string Recovery = Path.Combine(Data, "pending-device.txt");
    private readonly Sidecar worker = new();
    private bool closing, finished, started, ready;
    private string platform = "ios";
    private bool pending;
    private TaskCompletionSource<bool>? clearing;

    public MainWindow() => InitializeComponent();

    private async void LoadWindow(object sender, RoutedEventArgs args)
    {
        try
        {
            Directory.CreateDirectory(Data);
            if (App.Diagnostic)
            {
                Panel.IsEnabled = false;
                _ = EndDiagnosticOnTimeout();
            }
            if (!App.Diagnostic && File.Exists(Recovery))
            {
                pending = true;
                platform = File.ReadAllText(Recovery).Trim() == "android" ? "android" : "ios";
            }
            var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(Data, "WebView"));
            await Panel.EnsureCoreWebView2Async(env);
            if (closing) return;
            var web = Panel.CoreWebView2;
            web.SetVirtualHostNameToFolderMapping(Host, Path.Combine(AppContext.BaseDirectory, "web"),
                CoreWebView2HostResourceAccessKind.DenyCors);
            web.Settings.AreDefaultContextMenusEnabled = false;
            web.Settings.AreDevToolsEnabled = false;
            web.Settings.IsZoomControlEnabled = false;
            web.Settings.AreHostObjectsAllowed = false;
            web.Settings.UserAgent += " VRun/1.1.0 (Windows; +https://github.com/HuBowen1031/goodbye_school_running)";
            web.NavigationStarting += (_, e) => e.Cancel = e.Uri != Page || ready;
            web.NewWindowRequested += (_, e) =>
            {
                e.Handled = true;
                if (e.Uri == "https://www.openstreetmap.org/copyright")
                    Process.Start(new ProcessStartInfo(e.Uri) { UseShellExecute = true });
            };
            web.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
            web.WebMessageReceived += Message;
            web.ProcessFailed += (_, e) =>
            {
                if (!closing && e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited)
                    Close();
            };
            Panel.AllowExternalDrop = false;
            worker.Start(line => Dispatcher.InvokeAsync(() => Receive(line)),
                note => Dispatcher.InvokeAsync(() => { clearing?.TrySetResult(false); Post(new { @event = "fatal", message = note }); }));
            started = true;
            web.Navigate(Page);
        }
        catch (Exception ex)
        {
            if (!App.Diagnostic) MessageBox.Show("启动失败，请确认已完整解压并安装 Microsoft Edge WebView2 运行时。\n" + ex.Message, "VRun");
            Close();
        }
    }

    private async Task EndDiagnosticOnTimeout()
    {
        await Task.Delay(TimeSpan.FromSeconds(35));
        if (!closing) Close();
    }

    private void Post(object message)
    {
        if (ready && !closing) Panel.CoreWebView2.PostWebMessageAsJson(JsonSerializer.Serialize(message));
    }

    private void Receive(string line)
    {
        if (finished) return;
        using var doc = JsonDocument.Parse(line);
        var e = doc.RootElement;
        // 只有带完整连接快照的清理回执有效，会话自身也会发同名的中间事件。
        if (e.GetProperty("event").GetString() == "device" && e.TryGetProperty("connected", out _) &&
            e.TryGetProperty("cleared", out var cleared))
        {
            if (cleared.GetBoolean())
            {
                pending = false;
                try { File.Delete(Recovery); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            }
            clearing?.TrySetResult(!pending);
        }
        if (ready && !closing) Panel.CoreWebView2.PostWebMessageAsJson(line);
    }

    private async void Message(object? sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (closing || args.Source != Page) return;
        try
        {
            string json = args.WebMessageAsJson;
            using var doc = JsonDocument.Parse(json);
            var item = doc.RootElement;
            var name = item.GetProperty("command").GetString();
            if (name == "ready" && !ready)
            {
                ready = true;
                Post(new { @event = "ready", diagnostic = App.Diagnostic, recovery = pending ? platform : null,
                    iphone = !pending && !App.Diagnostic && Environment.GetCommandLineArgs().Contains("--iphone"),
                    tiles = Environment.GetEnvironmentVariable("VRUN_TILE_URL"),
                    crs = Environment.GetEnvironmentVariable("VRUN_TILE_CRS"),
                    attribution = Environment.GetEnvironmentVariable("VRUN_TILE_ATTRIBUTION") });
                return;
            }
            if (App.Diagnostic && name != "estimate")
            {
                App.Checked = ready && name == "ui.checked";
                _ = Dispatcher.InvokeAsync(Close);
                return;
            }
            if (ready && name == "route.save")
            {
                // 先退出 WebView2 事件回调，再打开模态窗口。
                await System.Windows.Threading.Dispatcher.Yield();
                if (closing) return;
                var dialog = new Microsoft.Win32.SaveFileDialog
                {
                    Title = "保存路线", FileName = "VRun-route.json", DefaultExt = ".json",
                    Filter = "VRun 路线 (*.json)|*.json"
                };
                if (dialog.ShowDialog(this) == true)
                {
                    try
                    {
                        var route = new { version = 1, points = item.GetProperty("points") };
                        File.WriteAllText(dialog.FileName, JsonSerializer.Serialize(route));
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                    {
                        MessageBox.Show(this, ex.Message, "无法保存路线");
                    }
                }
                return;
            }
            if (!ready || name is not ("device.status" or "device.cleanup" or "device.install" or
                "estimate" or "route.set" or "run.prepare" or "run.start" or "run.pause" or "run.resume" or "run.stop"))
                throw new InvalidOperationException("未知命令");
            if (name.StartsWith("device.", StringComparison.Ordinal))
            {
                var target = item.GetProperty("platform").GetString();
                if (target is not ("ios" or "android") || pending && platform != target)
                    throw new InvalidOperationException("请先清理当前设备");
                platform = target;
            }
            if (name == "run.prepare")
            {
                // 预置成功前就有可能改变设备位置。异常退出后只记平台，不落盘坐标。
                File.WriteAllText(Recovery, platform);
                pending = true;
            }
            await worker.WriteAsync(json);
        }
        catch (Exception ex) { Post(new { @event = "fatal", message = ex.Message }); }
    }

    private async void ClosingWindow(object? sender, CancelEventArgs e)
    {
        if (finished) return;
        e.Cancel = true;
        if (closing) return;
        closing = true;
        if (pending && started)
        {
            Title = "VRun · 正在停止并清理定位…";
            Panel.IsEnabled = false;
            clearing = new(TaskCreationOptions.RunContinuationsAsynchronously);
            try
            {
                await worker.WriteAsync(JsonSerializer.Serialize(new { command = "device.cleanup", platform }));
                await clearing.Task.WaitAsync(TimeSpan.FromSeconds(45));
            }
            catch (Exception ex) when (ex is TimeoutException or IOException or InvalidOperationException) { }
            if (pending && MessageBox.Show("未确认清理，手机可能仍在模拟定位。是否仍要退出？\n" +
                (platform == "android" ? "请在手机助手点「停止并清理」。" : "请连接原设备并执行「紧急清理」。"),
                "VRun", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
            {
                closing = false;
                Panel.IsEnabled = true;
                Title = "VRun";
                Post(new { @event = "recovery", platform });
                return;
            }
        }
        if (started) await worker.FinishAsync();
        finished = true;
        Panel.Dispose();
        _ = Dispatcher.InvokeAsync(Close);
    }
}
