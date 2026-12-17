using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Media.Imaging;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;
using Avalonia.VisualTree;
using LiveQR;

sealed class Visual : Application
{
    public override void Initialize()=>Styles.Add(new FluentTheme());
    public override void OnFrameworkInitializationCompleted()
    {
        var desktop=(IClassicDesktopStyleApplicationLifetime)ApplicationLifetime!;
        desktop.ShutdownMode=ShutdownMode.OnExplicitShutdown;
        var folder=Directory.CreateTempSubdirectory("LiveQR-ui-");
        async void Render()
        {
            int result=1;
            try {
                foreach(var lang in Language.Codes) {
                    var data=new Library(Path.Combine(folder.FullName,lang));
                    data.Preferences=new(lang,lang is "de" or "ja"?2:1);
                    if(lang!="en")data.Save(new Entry(Guid.NewGuid().ToString("N"),lang=="zh"?"活动报名":"Project signup","https://example.org/signup"));
                    var w=new MainWindow(data) {Width=900,Height=620,ShowActivated=false,ShowInTaskbar=false,
                        WindowStartupLocation=WindowStartupLocation.Manual,Position=new PixelPoint(-4000,-4000)};
                    w.Show();
                    await Dispatcher.UIThread.InvokeAsync(()=>{},DispatcherPriority.Background);
                    var labels=w.GetVisualDescendants().OfType<Button>().Select(x=>x.Content as string).ToList();
                    var tr=new Language(lang);
                    if(tr["本机草稿"].Contains("Mac"))throw new Exception("Wrong platform label");
                    if(!labels.Contains("＋  "+tr["新建固定二维码"]))throw new Exception("Creation control missing");
                    using var image=new RenderTargetBitmap(new PixelSize((int)w.Bounds.Width,(int)w.Bounds.Height));
                    image.Render(w);
                    if(Environment.GetEnvironmentVariable("LIVEQR_TEST_IMAGES") is string dir)image.Save(Path.Combine(dir,lang+".png"));
                    w.Close();
                }
                Console.WriteLine("PASS: seven desktop layouts");result=0;
            }
            catch(Exception e){Console.Error.WriteLine(e);}
            finally {folder.Delete(true);desktop.Shutdown(result);}
        }
        Dispatcher.UIThread.Post(Render);
        base.OnFrameworkInitializationCompleted();
    }
}
