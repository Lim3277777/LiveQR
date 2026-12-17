using System.Text;
using System.Text.Json;
using SkiaSharp;
using ZXing;
using ZXing.QrCode;
using ZXing.QrCode.Internal;

namespace LiveQR;

sealed class Notice(string key) : Exception(key);

static class Codes
{
    public static string WebLink(string input)
    {
        string text = input.Trim();
        if (!Uri.TryCreate(text, UriKind.Absolute, out var u) ||
            u.Scheme is not ("https" or "http") || string.IsNullOrEmpty(u.Host) ||
            u.UserInfo.Length != 0 || u.Port == 0 || text.Contains('\\') ||
            text.Any(c => char.IsWhiteSpace(c) || char.IsControl(c)))
            throw new Notice("请使用包含 HTTP 或 HTTPS 网页链接的二维码。");
        if (Encoding.UTF8.GetByteCount(text) > 2300)
            throw new Notice("这段内容太长，无法生成二维码。");
        return text;
    }

    public static byte[] Png(string target, int pixels = 1024)
    {
        var matrix = new QRCodeWriter().encode(WebLink(target), BarcodeFormat.QR_CODE, pixels, pixels,
            new Dictionary<EncodeHintType,object> {
                [EncodeHintType.ERROR_CORRECTION] = ErrorCorrectionLevel.M,
                [EncodeHintType.MARGIN] = 4, [EncodeHintType.CHARACTER_SET] = "UTF-8"
            });
        using var bitmap = new SKBitmap(pixels, pixels, SKColorType.Gray8, SKAlphaType.Opaque);
        var gray = new byte[bitmap.RowBytes * pixels];
        for (int y = 0; y < pixels; y++)
            for (int x = 0; x < pixels; x++)
                gray[y * bitmap.RowBytes + x] = matrix[x,y] ? (byte)0 : (byte)255;
        System.Runtime.InteropServices.Marshal.Copy(gray,0,bitmap.GetPixels(),gray.Length);
        using var png = bitmap.Encode(SKEncodedImageFormat.Png, 100);
        return png.ToArray();
    }

    public static string Read(byte[] data)
    {
        if (data.Length is 0 or > 20_000_000) throw new Notice("图片过大或无法读取。");
        using var file = new SKMemoryStream(data);
        using var codec = SKCodec.Create(file);
        if (codec is null || (long)codec.Info.Width * codec.Info.Height > 24_000_000)
            throw new Notice("图片过大或无法读取。");
        using var image = SKBitmap.Decode(codec, new SKImageInfo(codec.Info.Width, codec.Info.Height,
            SKColorType.Bgra8888, SKAlphaType.Premul)) ?? throw new Notice("无法读取图片。");
        var reader = new BarcodeReaderGeneric {
            Options = new() { TryHarder = true, PossibleFormats = new[] { BarcodeFormat.QR_CODE } }
        };
        var source = new RGBLuminanceSource(image.Bytes,image.Width,image.Height,RGBLuminanceSource.BitmapFormat.BGRA32);
        var found = reader.DecodeMultiple(source);
        if (found is { Length: > 1 }) throw new Notice("图片中有多个二维码，请裁剪到只剩一个。");
        var target = found?.FirstOrDefault()?.Text ?? reader.Decode(source)?.Text;
        if (string.IsNullOrEmpty(target)) throw new Notice("未识别到二维码。请选择清晰、完整的二维码截图。");
        return WebLink(target);
    }
}

sealed record Entry(string Path, string Name, string Target, string? UpdatedAt = null,
    bool Enabled = true, string Expiry = "", string HintHtml = "", string AnnouncementHtml = "",
    bool IsWechat = false, string Status = "")
{
    public string Display => string.IsNullOrWhiteSpace(Name) ? Path : Name;
}

sealed record Preferences(string Language, int Theme = 0, string Service = "");

sealed class Library(string folder)
{
    readonly string drafts = Path.Combine(folder, "drafts.json");
    readonly string prefs = Path.Combine(folder, "preferences.json");
    bool blocked;
    public List<Entry> Items { get; private set; } = [];
    public Preferences Preferences {
        get {
            try { return JsonSerializer.Deserialize<Preferences>(File.ReadAllBytes(prefs)) ?? new("en"); }
            catch { return new(System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName); }
        }
        set => Write(prefs, value);
    }

    public void Load()
    {
        try {
            if (!File.Exists(drafts)) return;
            var list = JsonSerializer.Deserialize<List<Entry>>(File.ReadAllBytes(drafts)) ?? throw new JsonException();
            if (list.Any(x => x is null || string.IsNullOrWhiteSpace(x.Name) ||
                !Guid.TryParseExact(x.Path, "N", out _) || Codes.WebLink(x.Target) != x.Target) ||
                list.DistinctBy(x => x.Path).Count() != list.Count) throw new JsonException();
            Items = list;
        }
        catch {
            blocked = true;
            throw new Notice("无法读取本机草稿。为保护原文件，已暂停写入。");
        }
    }

    public void Save(Entry item, bool remove = false)
    {
        if (blocked) throw new Notice("草稿文件需要修复。");
        var next = Items.Where(x => x.Path != item.Path).ToList();
        if (!remove) next.Insert(0, new(item.Path,item.Name,Codes.WebLink(item.Target)));
        Write(drafts, next);
        Items = next;
    }

    void Write(string path, object data)
    {
        Directory.CreateDirectory(folder);
        string tmp = path + "." + Guid.NewGuid().ToString("N");
        try {
            File.WriteAllBytes(tmp,JsonSerializer.SerializeToUtf8Bytes(data));
            File.Move(tmp, path, true);
        }
        finally { File.Delete(tmp); }
    }
}
