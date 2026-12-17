using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Themes.Fluent;

namespace LiveQR;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        using var single = new Mutex(true,@"Local\LiveQR.Desktop",out var first);
        if (!first) return 0;
        return AppBuilder.Configure<LiveApp>().UsePlatformDetect().StartWithClassicDesktopLifetime(args);
    }
}

sealed class LiveApp : Application
{
    public override void Initialize() => Styles.Add(new FluentTheme());
    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime life) {
            var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"LiveQR");
            life.MainWindow = new MainWindow(new Library(root));
        }
        base.OnFrameworkInitializationCompleted();
    }
}
