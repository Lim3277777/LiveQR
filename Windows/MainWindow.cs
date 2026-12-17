using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Avalonia.Threading;

namespace LiveQR;

sealed partial class MainWindow : Window
{
    readonly Library local;
    Preferences prefs;
    Language language;
    Service? service;
    List<Entry> online = [];
    Entry? selected;
    bool published, busy;
    readonly Bitmap brand;
    Bitmap? preview;
    TextBlock status = new();
    bool Dark => ActualThemeVariant == ThemeVariant.Dark;
    IBrush ColorOf(string light,string dark) => Brush.Parse(Dark ? dark : light);
    IBrush Ink => ColorOf("#17191C","#F3F4F5");
    IBrush Muted => ColorOf("#5E6470","#B3B9C3");
    IBrush Paper => ColorOf("#FFFFFF","#1E2024");
    IBrush Side => ColorOf("#F4F5F7","#17191D");
    IBrush Edge => ColorOf("#E0E3E7","#363A41");
    string T(string key) => language[key];

    public MainWindow(Library library)
    {
        local=library;
        prefs=local.Preferences;
        language=new(prefs.Language);
        Width=980; Height=670; MinWidth=820; MinHeight=586;
        WindowStartupLocation=WindowStartupLocation.CenterScreen;
        using var logo=typeof(MainWindow).Assembly.GetManifestResourceStream("Logo")!;
        brand=new Bitmap(logo);
        Icon=new WindowIcon(brand);
        ApplyTheme();
        ActualThemeVariantChanged+=(_,_)=>Dispatcher.UIThread.Post(()=>Render());
        Closed+=(_,_)=>{ service?.Dispose(); preview?.Dispose(); brand.Dispose(); };
        KeyDown+=(_,e)=>{
            if (!busy && e.Key==Key.N && e.KeyModifiers.HasFlag(KeyModifiers.Control)) {
                e.Handled=true; _=Run(()=>Edit(null,false));
            }
        };
        try { local.Load(); SelectFirst(); Render(); }
        catch(Exception ex) {Render(); Report(ex);}
    }
    void ApplyTheme() => RequestedThemeVariant=prefs.Theme switch {
        1=>ThemeVariant.Light,2=>ThemeVariant.Dark,_=>ThemeVariant.Default
    };
    void SelectFirst()
    {
        published=online.Count>0;
        selected=online.FirstOrDefault()??local.Items.FirstOrDefault();
    }
    TextBlock Text(string value,double size=14,bool strong=false,IBrush? color=null) => new() {
        Text=value,Foreground=color??Ink,FontSize=size,FontWeight=strong?FontWeight.SemiBold:FontWeight.Normal,
        VerticalAlignment=VerticalAlignment.Center,TextWrapping=TextWrapping.Wrap
    };
    TextBlock Line(string value,double size=14,bool strong=false,IBrush? color=null)
    {
        var t=Text(value,size,strong,color);
        t.TextWrapping=TextWrapping.NoWrap;t.TextTrimming=TextTrimming.CharacterEllipsis;
        ToolTip.SetTip(t,value);return t;
    }
    Button ActionButton(string label,Func<Task>? run,bool primary=false,bool danger=false)
    {
        var b=new Button {
            Content=label,MinHeight=38,FontSize=14,Padding=new Thickness(15,8),
            Background=danger?Brush.Parse("#B32B37"):primary?Ink:Paper,
            Foreground=danger?Brushes.White:primary?Paper:Ink,
            BorderBrush=danger||primary?Brushes.Transparent:Edge,BorderThickness=new Thickness(1),
            CornerRadius=new CornerRadius(9),HorizontalContentAlignment=HorizontalAlignment.Center,
            VerticalContentAlignment=VerticalAlignment.Center,Cursor=new Cursor(StandardCursorType.Hand)
        };
        if(run!=null)b.Click+=async (_,_)=>await Run(run);
        return b;
    }
    static void Add(Grid g,Control item,int row,int column)
    {
        Grid.SetRow(item,row);Grid.SetColumn(item,column);g.Children.Add(item);
    }
    async Task Run(Func<Task> action)
    {
        if(busy)return;
        busy=true;
        var root=Content as Control;
        if(root!=null) root.IsEnabled=false;
        try { await action(); }
        catch(Exception ex) {Report(ex);}
        finally {busy=false;if(root!=null)root.IsEnabled=true;}
    }
    string ErrorText(Exception ex) => T(ex switch {
        Notice n=>n.Message,
        HttpRequestException or TaskCanceledException=>"暂时无法连接。",
        IOException or UnauthorizedAccessException=>"无法保存，请检查文件权限。",
        _=>"无法完成操作，请重试。"
    });
    void Report(Exception ex) {status.Foreground=ColorOf("#B32630","#FF969C");status.Text=ErrorText(ex);}
    void Tell(string key) {status.Foreground=Muted; status.Text=T(key);}
    void Render()
    {
        Title=T("活码台");
        Background=Paper;
        var grid=new Grid {ColumnDefinitions=new("252,*")};
        var nav=new Grid {RowDefinitions=new("Auto,Auto,*,Auto"),Margin=new Thickness(16,22,16,18)};
        var wordmark=new StackPanel {Orientation=Orientation.Horizontal,Spacing=10,Margin=new Thickness(4,0,4,20)};
        wordmark.Children.Add(new Image {Source=brand,Width=40,Height=40});
        wordmark.Children.Add(Text(Title,21,true));
        Add(nav,wordmark,0,0);
        var create=ActionButton("＋  "+T("新建固定二维码"),()=>Edit(null,false),true);
        create.HorizontalAlignment=HorizontalAlignment.Stretch;ToolTip.SetTip(create,"Ctrl+N");
        Add(nav,create,1,0);
        var items=new StackPanel {Spacing=4};
        Section(items,online,true);
        Section(items,local.Items,false);
        Add(nav,new ScrollViewer { Content=items,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled },2,0);
        var contact=new StackPanel {Spacing=8,Margin=new Thickness(0,10,0,0)};
        if(service!=null) {
            contact.Children.Add(Line(service.Origin.Host,13,false,Muted));
            var links=new WrapPanel();
            links.Children.Add(ActionButton(T("刷新"),Refresh));
            links.Children.Add(ActionButton(T("断开连接"),()=>{
                service.Dispose();service=null;online.Clear();SelectFirst();Render();return Task.CompletedTask;
            }));
            contact.Children.Add(links);
        } else {
            var login=ActionButton(T("连接已有服务"),Connect);
            login.HorizontalAlignment=HorizontalAlignment.Stretch;contact.Children.Add(login);
        }
        Add(nav,contact,3,0);
        Add(grid,new Border {Child=nav,Background=Side,BorderBrush=Edge,BorderThickness=new Thickness(0,0,1,0)},0,0);
        var page=new Grid {RowDefinitions=new("Auto,*,Auto"),Margin=new Thickness(24,20,24,20)};
        var top=new Grid {ColumnDefinitions=new("*,Auto,Auto")};
        Add(top,Line(T("固定二维码"),19,true),0,0);
        var theme=Picker([T("跟随系统"),T("浅色"),T("深色")],Math.Clamp(prefs.Theme,0,2),T("外观"),i=>{
            prefs=prefs with {Theme=i};ApplyTheme();
        });
        Add(top,theme,0,1);
        var locale=Picker(Language.Names,language.Index,T("语言"),i=>{
            prefs=prefs with {Language=Language.Codes[i]};language=new(prefs.Language);
        });
        Add(top,locale,0,2);
        Add(page,top,0,0);
        var detail=new StackPanel {Spacing=15,HorizontalAlignment=HorizontalAlignment.Stretch,
            VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,16)};
        preview?.Dispose();preview=null;
        if(selected is { } item) ShowItem(detail,item,published);
        else {
            detail.Children.Add(new Image {Source=brand,Width=96,Height=96});
            detail.Children.Add(Centered(T("新建固定二维码"),24,true));
            detail.Children.Add(Centered(T("选择截图或输入网页链接"),14,false,Muted));
            var choices=new StackPanel {Spacing=10,HorizontalAlignment=HorizontalAlignment.Center};
            var start=ActionButton(T("选择二维码截图"),async()=>{
                var url=await Choose(this);if(url!=null)await Edit(null,false,url);
            },true);
            start.HorizontalAlignment=HorizontalAlignment.Stretch;choices.Children.Add(start);
            var paste=ActionButton(T("粘贴截图或链接"),async()=>await Edit(null,false,await Paste(this)));
            paste.HorizontalAlignment=HorizontalAlignment.Stretch;choices.Children.Add(paste);
            detail.Children.Add(choices);
        }
        Add(page,new ScrollViewer {Content=detail,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled},1,0);
        status=Centered("",13,false,Muted);status.MinHeight=24;
        Add(page,status,2,0);Add(grid,page,0,1);Content=grid;
    }
    TextBlock Centered(string value,double size,bool strong=false,IBrush? color=null)
    {
        var t=Text(value,size,strong,color);t.TextAlignment=TextAlignment.Center;return t;
    }
    ComboBox Picker(string[] options,int index,string label,Action<int> apply)
    {
        var box=new ComboBox {ItemsSource=options,SelectedIndex=index,Margin=new Thickness(8,0,0,0),
            CornerRadius=new CornerRadius(8),MinWidth=98};
        ToolTip.SetTip(box,label);
        box.SelectionChanged+=(_,_)=>{
            int i=box.SelectedIndex;
            if(i<0||i==index||busy)return;
            apply(i);Render();
            try {local.Preferences=prefs;} catch(Exception ex){Report(ex);}
        };
        return box;
    }
    void Section(StackPanel items,List<Entry> list,bool live)
    {
        if(live && service==null)return;
        var heading=Text(T(live?"已发布":"本机草稿")+"   "+list.Count,12,true,Muted);
        heading.Margin=new Thickness(6,22,0,5);items.Children.Add(heading);
        foreach(var row in list) {
            bool active=published==live && selected?.Path==row.Path;
            var select=new Button {
                Content=Line(row.Display,14,active),Background=active?ColorOf("#E1E4E9","#353941"):Brushes.Transparent,
                HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Stretch,
                Padding=new Thickness(11,10),BorderThickness=new Thickness(0),CornerRadius=new CornerRadius(8)
            };
            select.Click+=(_,_)=>{selected=row;published=live;Render();};
            items.Children.Add(select);
        }
    }
    void ShowItem(StackPanel panel,Entry item,bool live)
    {
        var data=live?service!.Link(item):item.Target;
        panel.Children.Add(Centered(T(live?"已发布":"本机草稿"),13,true,Muted));
        var name=Centered(item.Display,24,true);name.MaxLines=2;name.TextTrimming=TextTrimming.CharacterEllipsis;
        panel.Children.Add(name);
        preview=new Bitmap(new MemoryStream(Codes.Png(data,640)));
        var image=new Image {Source=preview,Width=216,Height=216};
        RenderOptions.SetBitmapInterpolationMode(image,BitmapInterpolationMode.None);
        panel.Children.Add(new Border {Child=image,HorizontalAlignment=HorizontalAlignment.Center,
            Background=Brushes.White,BorderBrush=Edge,BorderThickness=new Thickness(1),Padding=new Thickness(8),CornerRadius=new CornerRadius(19)});
        var url=Line(data,13,false,Muted);url.TextAlignment=TextAlignment.Center;panel.Children.Add(url);
        if(live && (!item.Enabled || item.Expiry.Length>0))
            panel.Children.Add(Centered(item.Enabled?T("有效期至 %@").Replace("%@",item.Expiry):T("此二维码已停用"),13,true));
        var bar=new WrapPanel {HorizontalAlignment=HorizontalAlignment.Center};
        void Put(string text,Func<Task> action,bool main=false) {
            var b=ActionButton(T(text),action,main); b.Margin=new Thickness(4);bar.Children.Add(b);
        }
        if(live) {
            Put("保存固定二维码…",()=>Export(item),true);
            Put("复制固定链接",async()=>{await Clipboard!.SetTextAsync(data);Tell("固定链接已复制");});
            Put("编辑页面二维码…",()=>Edit(item,true));
        } else {
            Put("发布二维码",()=>Publish(item),true);
            Put("编辑草稿…",()=>Edit(item,false));
        }
        panel.Children.Add(bar);
        var more=new StackPanel {Orientation=Orientation.Horizontal,Spacing=12,HorizontalAlignment=HorizontalAlignment.Center};
        if(live)more.Children.Add(ActionButton(T("核对页面二维码"),()=>Verify(item)));
        var remove=ActionButton(T("删除"),()=>Delete(item,live));
        remove.Foreground=ColorOf("#AE2530","#FE9E9E");more.Children.Add(remove);
        panel.Children.Add(more);
    }
}
