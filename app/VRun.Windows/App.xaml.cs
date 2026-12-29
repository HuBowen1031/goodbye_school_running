using System.Windows;

namespace VRun;

public partial class App : Application
{
    public static bool Diagnostic { get; } = Environment.GetCommandLineArgs().Contains("--self-test");
    public static bool Checked { get; set; }
    private Mutex? instance;
    protected override void OnStartup(StartupEventArgs e)
    {
        instance = new Mutex(true, @"Local\VRun.Windows.Desktop", out var created);
        if (!created)
        {
            if (!Diagnostic) MessageBox.Show("VRun 已在运行，请回到原窗口操作。", "VRun");
            Shutdown();
            return;
        }
        base.OnStartup(e);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        if (Diagnostic) e.ApplicationExitCode = Checked ? 0 : 2;
        instance?.Dispose();
        base.OnExit(e);
    }
}
