using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;

namespace LiveQR;

sealed partial class MainWindow
{
    async Task<string?> Choose(Window window)
    {
        var files=await window.StorageProvider.OpenFilePickerAsync(new() {
            Title=T("选择二维码截图"),AllowMultiple=false,FileTypeFilter=[FilePickerFileTypes.ImageAll]
        });
        if(files.Count==0)return null;
        await using var input=await files[0].OpenReadAsync();
        if(input.Length>20_000_000)throw new Notice("图片过大或无法读取。");
        using var bytes=new MemoryStream();
        await input.CopyToAsync(bytes);
        return await Task.Run(()=>Codes.Read(bytes.ToArray()));
    }

    async Task<string> Paste(Window w)
    {
        if(w.Clipboard is {} clipboard) {
            using var bitmap=await clipboard.TryGetBitmapAsync();
            if(bitmap!=null) {
                using var data=new MemoryStream();
                bitmap.Save(data);
                return await Task.Run(()=>Codes.Read(data.ToArray()));
            }
            if(await clipboard.TryGetTextAsync() is {Length:>0} text)return Codes.WebLink(text);
        }
        throw new Notice("请先复制二维码截图或网页链接。");
    }
    TextBox Field(string label,string? value=null) => new() {
        Watermark=label,Text=value,CornerRadius=new CornerRadius(8),Padding=new Thickness(12,10),
        MaxLength=2400,FontSize=15
    };
    // The owner stays disabled for the whole operation. Dialog actions use their own lock.
    async Task<bool> Dialog(string title,string verb,Control[] fields,Func<Task> save,
        TextBox? focus=null,bool danger=false,Action<Window,Action<Func<Task>>>? setup=null)
    {
        var w=new Window {Title=title,Width=508,SizeToContent=SizeToContent.Height,CanResize=false,
            ShowInTaskbar=false,WindowStartupLocation=WindowStartupLocation.CenterOwner,Background=Paper,
            RequestedThemeVariant=RequestedThemeVariant,Icon=Icon};
        var body=new StackPanel {Margin=new Thickness(26),Spacing=14};
        body.Children.Add(Text(title,21,true));
        foreach(var item in fields)body.Children.Add(item);
        var message=Text("",13,false,ColorOf("#B32630","#FE9E9E"));
        body.Children.Add(message);
        var buttons=new StackPanel {Orientation=Orientation.Horizontal,Spacing=10,HorizontalAlignment=HorizontalAlignment.Right};
        var cancel=ActionButton(T("取消"),null);
        var ok=ActionButton(verb,null,!danger,danger);
        bool waiting=false;
        async Task Execute(Func<Task> action,bool done=false)
        {
            if(waiting)return;
            waiting=true;body.IsEnabled=false;message.Text=T("处理中…");
            bool success=false;
            try {await action();message.Text="";success=true;}
            catch(Exception ex){message.Text=ErrorText(ex);}
            finally {waiting=false;body.IsEnabled=true;}
            if(success&&done)w.Close(true);
        }
        ok.Click+=async(_,_)=>await Execute(save,true);
        cancel.Click+=(_,_)=>w.Close(false);
        cancel.IsCancel=true;
        ok.IsDefault=!danger;
        buttons.Children.Add(cancel);buttons.Children.Add(ok);body.Children.Add(buttons);
        w.Content=body;
        w.Closing+=(_,e)=>{ if(waiting)e.Cancel=true; };
        w.Opened+=(_,_)=>focus?.Focus();
        setup?.Invoke(w,action=>_=Execute(action));
        return await w.ShowDialog<bool>(this);
    }

    async Task Edit(Entry? old,bool live,string? seed=null)
    {
        var name=Field(T("二维码名称"),old?.Name);name.MaxLength=100;
        var target=Field("https://example.org",seed??old?.Target);
        var pick=ActionButton(T("选择二维码截图"),null);
        var paste=ActionButton(T("粘贴截图或链接"),null);
        var tools=new WrapPanel();
        pick.Margin=new Thickness(0,0,8,6);paste.Margin=new Thickness(0,0,0,6);
        tools.Children.Add(pick);tools.Children.Add(paste);
        Entry? result=null;
        string header=T(old==null?"新建固定二维码":live?"编辑页面二维码":"编辑草稿");
        var accepted=await Dialog(header,T(live?"更新页面二维码":"保存草稿"),
            [name,Text(T("二维码指向的网页"),14,true),target,tools],async()=>{
                var title=name.Text?.Trim()??"";
                if(title.Length==0){name.Focus();throw new Notice("请输入二维码名称。");}
                var url=Codes.WebLink(target.Text??"");
                var entry=old==null?new Entry(Guid.NewGuid().ToString("N"),title,url):old with{Name=title,Target=url};
                if(live)result=await service!.Save(entry,old);
                else {local.Save(entry);result=entry;}
            },name,setup:(w,execute)=>{
                pick.Click+=(_,_)=>execute(async()=>{
                    var link=await Choose(w);if(link!=null)target.Text=link;
                });
                paste.Click+=(_,_)=>execute(async()=>target.Text=await Paste(w));
            });
        if(!accepted||result==null)return;
        if(live)online=online.Select(x=>x.Path==result.Path?result:x).ToList();
        selected=result;published=live;Render();
        if(live)await Verify(result);
    }

    async Task Connect()
    {
        var url=Field("https://…",prefs.Service);
        var password=Field(T("管理密码"));password.PasswordChar='●';
        var accepted=await Dialog(T("连接已有服务"),T("连接"),
            [Text(T("服务网址"),14,true),url,password],async()=>{
                var candidate=new Service(url.Text??"");
                try {
                    var rows=await candidate.Login(password.Text??"");
                    var next=prefs with {Service=candidate.Origin.AbsoluteUri};
                    local.Preferences=next;prefs=next;
                    service=candidate;online=rows;
                }
                catch {candidate.Dispose();throw;}
            },string.IsNullOrEmpty(url.Text)?url:password);
        password.Text="";
        if(accepted){SelectFirst();Render();}
    }

    async Task Refresh()
    {
        online=await service!.List();
        if(published)selected=online.Find(x=>x.Path==selected?.Path);
        if(selected==null)SelectFirst();
        Render();
    }

    async Task Publish(Entry draft)
    {
        if(service==null)await Connect();
        if(service==null)return;
        if(online.Find(x=>x.Path==draft.Path) is { } existing) {
            selected=existing;published=true;Render();Tell("此二维码已发布");return;
        }
        if(!await Dialog(T("发布二维码"),T("发布二维码"),
            [Text(draft.Display,16,true),Text(draft.Target,14,false,Muted),Text(service.Origin.Host,14,true)],
            ()=>Task.CompletedTask))return;
        Tell("处理中…");
        var saved=await service.Save(draft,null);
        online.Insert(0,saved);
        selected=saved;published=true;
        try {local.Save(draft,true);}
        finally {Render();}
        await Verify(saved);
    }

    async Task Verify(Entry item)
    {
        Tell("正在核对…");
        await service!.Verify(item);Tell("已核对");
    }

    async Task Delete(Entry item,bool live)
    {
        var title=T("删除「%@」？").Replace("%@",item.Display);
        bool removed=await Dialog(title,T("删除"),
            [Text(T(live?"删除后，已分享的固定二维码将失效。":"此草稿将从本机删除。")),
             Text(live?service!.Link(item):item.Target,13,false,Muted)],
            async()=>{
                if(live){await service!.Delete(item);online.Remove(item);}
                else local.Save(item,true);
            },danger:true);
        if(removed){SelectFirst();Render();}
    }
    async Task Export(Entry item)
    {
        string safe=string.Concat(item.Display.Select(c=>Path.GetInvalidFileNameChars().Contains(c)?'-':c));
        var file=await StorageProvider.SaveFilePickerAsync(new() {
            Title=T("保存固定二维码…"),DefaultExtension="png",SuggestedFileName=safe+T("-固定二维码.png"),
            ShowOverwritePrompt=true, FileTypeChoices=[FilePickerFileTypes.ImagePng]
        });
        if(file==null)return;
        var png=Codes.Png(service!.Link(item));
        await using var output=await file.OpenWriteAsync();
        if(output.CanSeek)output.SetLength(0);
        await output.WriteAsync(png);Tell("固定二维码已保存");
    }
}
