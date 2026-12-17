using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LiveQR;

// One session per origin. The password is never written to settings or used for verification.
sealed class Service : IDisposable
{
    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    readonly HttpClient admin;
    public Uri Origin { get; }
    public Service(string address)
    {
        if (!Uri.TryCreate(address.Trim(),UriKind.Absolute,out var u) ||
            (u.Scheme != "https" && !(u.Scheme == "http" && u.Host == "127.0.0.1")) || u.UserInfo != "" || u.Query != "" || u.Fragment != "" ||
            u.AbsolutePath is not ("/" or "/admin" or "/admin/") || u.Host == "")
            throw new Notice("请输入你的 LiveQR 服务的 HTTPS 地址。");
        Origin = new Uri(u.GetLeftPart(UriPartial.Authority));
        admin = Client(true);
    }
    HttpClient Client(bool auth) => new(new HttpClientHandler {
        AllowAutoRedirect = false, UseCookies = auth, CookieContainer = new CookieContainer()
    }) { BaseAddress = Origin, Timeout = TimeSpan.FromSeconds(25),
        MaxResponseContentBufferSize = auth ? 48_000_000 : 12_000_000 };

    public string Link(Entry item)
    {
        if (!Regex.IsMatch(item.Path, @"\A[a-zA-Z0-9_-]+\z")) throw new Notice("记录格式不正确");
        return new Uri(Origin,item.Path).AbsoluteUri;
    }

    async Task<JsonElement> Send(HttpMethod method,string route,object? body = null)
    {
        using var request = new HttpRequestMessage(method,route);
        if (body != null) request.Content = JsonContent.Create(body);
        using var response = await admin.SendAsync(request);
        if (!response.IsSuccessStatusCode) throw new Notice(response.StatusCode switch {
            HttpStatusCode.Unauthorized => route == "api/login" ? "密码错误，请重试" : "请重新连接服务。",
            HttpStatusCode.Conflict or HttpStatusCode.NotFound => "记录已变化，请刷新后重试",
            _ => "服务暂时不可用，请稍后重试。"
        });
        return await response.Content.ReadFromJsonAsync<JsonElement>();
    }

    public async Task<List<Entry>> Login(string password)
    {
        var flags = await Send(HttpMethod.Post,"api/login",new {password});
        if (!flags.TryGetProperty("supportsConditionalWrites",out var supports) || !supports.GetBoolean() ||
            !flags.TryGetProperty("supportsRename",out var rename) || !rename.GetBoolean())
            throw new Notice("请先更新 LiveQR 服务。");
        return await List();
    }

    public async Task<List<Entry>> List()
    {
        var export = await Send(HttpMethod.Get,"api/mappings/export");
        var entries = export.GetProperty("items").Deserialize<List<Entry>>(Json) ?? throw new JsonException();
        var result = entries.Where(x => x.IsWechat).ToList();
        foreach (var item in result) {
            _ = Link(item);
            if (item.Target == null || item.Expiry == null || string.IsNullOrWhiteSpace(item.UpdatedAt))
                throw new Notice("记录格式不正确");
        }
        if (result.DistinctBy(x=>x.Path).Count()!=result.Count) throw new Notice("记录格式不正确");
        return result;
    }

    public async Task<Entry> Save(Entry item, Entry? previous)
    {
        string target = Codes.WebLink(item.Target);
        if (new Uri(target).GetLeftPart(UriPartial.Path).TrimEnd('/') == Link(item))
            throw new Notice("请选择要显示在页面上的二维码截图，不能使用固定二维码本身。");
        if (previous != null && (previous.Path != item.Path || string.IsNullOrWhiteSpace(previous.UpdatedAt)))
            throw new Notice("记录已变化，请刷新后重试");
        var fields = new Dictionary<string,object?> { ["name"] = item.Name };
        if (previous != null) {
            fields["originalPath"] = previous.Path;
            fields["expectedUpdatedAt"] = previous.UpdatedAt;
        }
        if (previous?.Target != target) {
            fields["target"] = target;
            fields["path"] = item.Path;
            fields["isWechat"] = true; // Existing LiveQR wire format for QR display pages.
            fields["enabled"] = previous?.Enabled ?? true;
            fields["expiry"] = previous?.Expiry ?? "";
            fields["hintHtml"] = previous?.HintHtml ?? "";
            fields["announcementHtml"] = previous?.AnnouncementHtml ?? "";
            fields["qrCodeData"] = "data:image/png;base64," +
                Convert.ToBase64String(await Task.Run(() => Codes.Png(target)));
        }
        var response = await Send(previous == null ? HttpMethod.Post : HttpMethod.Put, "api/mapping",fields);
        var saved = response.Deserialize<Entry>(Json);
        if (saved is not { IsWechat:true } || saved.Target != target || saved.Path != item.Path ||
            string.IsNullOrEmpty(saved.UpdatedAt)) throw new Notice("请重新连接服务，获取最新的二维码记录。");
        return saved;
    }

    public async Task Verify(Entry item)
    {
        using var reader = Client(false);
        using var request = new HttpRequestMessage(HttpMethod.Get,Link(item));
        request.Headers.CacheControl = new() { NoCache = true };
        using var response = await reader.SendAsync(request);
        if (response.StatusCode != HttpStatusCode.OK) throw new Notice("固定网址暂时无法打开。");
        var html = await response.Content.ReadAsStringAsync();
        var match = Regex.Match(html, """<img\s+class=["']qr["']\s+src=["']data:image/[^;,]+;base64,([A-Za-z0-9+/=]+)["']""",
            RegexOptions.IgnoreCase,TimeSpan.FromSeconds(1));
        if (!match.Success) throw new Notice("无法识别页面上的二维码。");
        var decoded = await Task.Run(() => Codes.Read(Convert.FromBase64String(match.Groups[1].Value)));
        if (decoded != item.Target) throw new Notice("页面上的二维码与本次保存的链接不一致。");
    }

    public async Task Delete(Entry item)
    {
        if (string.IsNullOrWhiteSpace(item.UpdatedAt)) throw new Notice("记录已变化，请刷新后重试");
        var result = await Send(HttpMethod.Delete,"api/mapping",new {item.Path, expectedUpdatedAt = item.UpdatedAt});
        if (result.GetProperty("path").GetString() != item.Path) throw new Notice("记录已变化，请刷新后重试");
    }
    public void Dispose() => admin.Dispose();
}
