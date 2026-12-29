using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace VRun;

/// 单个窗口对应一个侧车。标准输出严格按行读取，诊断流独立排空。
internal sealed class Sidecar
{
    private readonly Process child = new();
    private readonly SemaphoreSlim sending = new(1, 1);
    private static readonly Encoding Utf8 = new UTF8Encoding(false);
    private volatile bool closing;

    public void Start(Action<string> receive, Action<string> onExit)
    {
        string root = AppContext.BaseDirectory;
        string runtime = Path.Combine(root, "runtime", "python.exe");
        var start = new ProcessStartInfo
        {
            FileName = runtime,
            WorkingDirectory = root,
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = Utf8, StandardOutputEncoding = Utf8, StandardErrorEncoding = Utf8
        };
        if (!File.Exists(runtime))
        {
            // 仅源码调试走本地环境。发行目录缺文件时禁止从当前目录搜索解释器。
            var dev = Environment.GetEnvironmentVariable("VRUN_PYTHON");
            if (string.IsNullOrEmpty(dev) || !Path.IsPathFullyQualified(dev) || !File.Exists(dev))
                throw new FileNotFoundException("未找到内置 Python。请完整解压安装包后重试。");
            var directory = new DirectoryInfo(root);
            while (directory != null && !File.Exists(Path.Combine(directory.FullName, "src", "vrun", "ipc.py")))
                directory = directory.Parent;
            if (directory == null) throw new DirectoryNotFoundException("未找到侧车源码");
            start.FileName = dev;
            start.WorkingDirectory = directory.FullName;
            start.Environment["PYTHONPATH"] = Path.Combine(directory.FullName, "src");
        }
        foreach (var arg in new[] { "-X", "utf8", "-B", "-u", "-m", "vrun", "serve" })
            start.ArgumentList.Add(arg);
        child.StartInfo = start;
        child.Start();
        _ = Task.Run(async () =>
        {
            string last = "";
            var diagnostics = Task.Run(async () =>
            {
                while (await child.StandardError.ReadLineAsync() is { } line)
                    if (!string.IsNullOrWhiteSpace(line)) last = line;
            });
            try
            {
                while (await child.StandardOutput.ReadLineAsync() is { } line)
                {
                    try
                    {
                        using var document = JsonDocument.Parse(line);
                        if (document.RootElement.ValueKind == JsonValueKind.Object &&
                            document.RootElement.TryGetProperty("event", out _)) receive(line);
                    }
                    catch (JsonException) { last = "侧车返回无效消息"; }
                }
                await diagnostics;
            }
            catch (IOException ex) { last = ex.Message; }
            if (!closing) onExit("侧车已退出，请重新启动 VRun。" + last);
        });
    }

    public async Task WriteAsync(string json)
    {
        await sending.WaitAsync();
        try
        {
            if (closing || child.HasExited) throw new IOException("侧车不可用");
            await child.StandardInput.WriteLineAsync(json);
            await child.StandardInput.FlushAsync();
        }
        finally { sending.Release(); }
    }

    public async Task FinishAsync()
    {
        closing = true;
        // 发送 EOF 触发 Python finally。禁止在注入或设备清理过程中强杀。
        try
        {
            child.StandardInput.Close();
            await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(8));
        }
        catch (Exception e) when (e is IOException or TimeoutException or InvalidOperationException) { }
        finally { child.Dispose(); }
    }
}
