using LiveQR;
using Avalonia;
using System.Diagnostics;
using System.Reflection;

static class Roundtrip
{
    static void Check(bool yes) { if (!yes) throw new Exception("Check failed"); }
    static async Task Reject(Func<Task> action)
    {
        try {await action();} catch (Notice) {return;}
        throw new Exception("Expected rejection");
    }
    [STAThread]
    static int Main(string[] args)
    {
        if (args.Contains("--ui")) return AppBuilder.Configure<Visual>().UsePlatformDetect().StartWithClassicDesktopLifetime(args);
        Run().GetAwaiter().GetResult();
        return 0;
    }
    static async Task Run()
    {
        var dir=Directory.CreateTempSubdirectory("LiveQR-checks-");
        using var local = Process.Start(new ProcessStartInfo("node","--experimental-sqlite Tests/Loopback.mjs")
            {UseShellExecute=false,RedirectStandardOutput=true})!;
        try {
            var endpoint = await local.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(10));
            Check(endpoint != null && endpoint.StartsWith("http://127.0.0.1:"));
            var a = "https://example.org/a?test=1";
            var b = "https://example.org/b?new=2";
            Check(Codes.Read(Codes.Png(a)) == a);
            Check(Codes.Read(Codes.Png("https://example.org/报名"))=="https://example.org/报名");
            foreach (var text in new[]{"not a url","javascript:void(0)","https://a:b@example.org","https://example.org/a b"})
                await Reject(()=>Task.FromResult(Codes.WebLink(text)));
            var store = new Library(dir.FullName);
            var item = new Entry(Guid.NewGuid().ToString("N"),"Sample",a);
            store.Save(item);
            var another = new Library(dir.FullName);
            another.Load();Check(another.Items.Single()==item);
            using var service=new Service(endpoint!);
            await Reject(()=>service.Login("wrong"));
            Check((await service.Login("fixture-only")).Count==0);
            var published = await service.Save(item,null);
            await service.Verify(published);
            var printed = Codes.Png(service.Link(published));
            var current = (await service.List()).Single();
            await Reject(()=>service.Save(current with {Target=service.Link(current)},current));
            var updated=await service.Save(current with {Target=b},current);
            await Reject(()=>service.Delete(current));
            await Reject(()=>service.Save(current with {Name="stale"},current));
            updated=await service.Save(updated with {Name="中文"},updated);
            Check(Codes.Read(printed)==service.Link(updated) && updated.Target==b);
            await service.Verify(updated);
            await service.Delete(updated);
            Check((await service.List()).Count==0);
            await Reject(()=>service.Verify(updated));
            store.Save(item,true);
            Check(store.Items.Count==0);
            File.WriteAllText(Path.Combine(dir.FullName,"drafts.json"),"{");
            var corrupt = new Library(dir.FullName);
            await Reject(()=>Task.Run(corrupt.Load));
            await Reject(()=>Task.Run(()=>corrupt.Save(item)));
            Console.WriteLine("PASS: drafts, validation, PNG, Worker login, publish, A/B, rename, conflict, verify, delete");
            foreach(var code in Language.Codes) { var lang=new Language(code); Check(code=="zh" || lang["选择二维码截图"]!="选择二维码截图"); }
        }
        finally { if(!local.HasExited) local.Kill(); dir.Delete(true); }
    }
}
