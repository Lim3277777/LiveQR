using System.Text.Json;

namespace LiveQR;

sealed class Language
{
    public static readonly string[] Codes = ["zh","en","ja","ko","es","fr","de"];
    public static readonly string[] Names = ["简体中文","English","日本語","한국어","Español","Français","Deutsch"];
    public int Index { get; }
    readonly Dictionary<string,string> values = new();

    public Language(string code)
    {
        int i = Array.IndexOf(Codes,code);
        Index = i < 0 ? 1 : i;
        if (Index == 0) return;
        var assembly = typeof(Language).Assembly;
        var name = assembly.GetManifestResourceNames().Single(x =>
            x.Replace('\\','/') == Codes[Index]+".lproj/Localizable.strings");
        using var input = new StreamReader(assembly.GetManifestResourceStream(name)!);
        while (input.ReadLine() is { } line) {
            if (line.Length == 0) continue;
            var pair = line.TrimEnd(';').Split(" = ",2);
            values.Add(JsonSerializer.Deserialize<string>(pair[0])!,JsonSerializer.Deserialize<string>(pair[1])!);
        }
        if (code == "ja") values["本机草稿"] = "この端末の下書き";
        foreach (var row in Extra.Split('\n',StringSplitOptions.RemoveEmptyEntries)) {
            var fields = row.Trim().Split('|');
            values.Add(fields[0], fields[Index]);
        }
    }
    public string this[string key] => values.GetValueOrDefault(key,key);
    const string Extra = """
    连接已有服务|Connect to a service|既存のサービスに接続|기존 서비스 연결|Conectar a un servicio|Connexion à un service|Mit Dienst verbinden
    刷新|Refresh|更新|새로 고침|Actualizar|Actualiser|Aktualisieren
    断开连接|Disconnect|接続を解除|연결 끊기|Desconectar|Déconnexion|Trennen
    选择截图或输入网页链接|Choose a screenshot or enter a web link|画像を選択するか、URLを入力|스크린샷 선택 또는 웹 주소 입력|Elige una captura o introduce un enlace|Choisissez une capture ou saisissez un lien|Screenshot wählen oder Link eingeben
    此草稿将从本机删除。|This draft will be deleted from this device.|この端末から下書きを削除します。|이 기기에서 초안이 삭제됩니다.|Se eliminará el borrador de este dispositivo.|Le brouillon sera supprimé de cet appareil.|Der Entwurf wird auf diesem Gerät gelöscht.
    无法保存，请检查文件权限。|Unable to save. Check file permissions.|保存できません。アクセス権を確認してください。|저장할 수 없습니다. 파일 권한을 확인하세요.|No se puede guardar. Revisa los permisos.|Vérifiez les autorisations du fichier.|Speichern fehlgeschlagen. Dateirechte prüfen.
    请先更新 LiveQR 服务。|Update your LiveQR service first.|LiveQRサービスを更新してください。|먼저 LiveQR 서비스를 업데이트하세요.|Actualiza primero el servicio LiveQR.|Mettez à jour le service LiveQR.|Bitte zuerst den LiveQR-Dienst aktualisieren.
    图片过大或无法读取。|Image too large or unreadable.|画像が大きすぎるか、読み込めません。|이미지가 너무 크거나 읽을 수 없습니다.|Imagen demasiado grande o ilegible.|Image trop grande ou illisible.|Bild zu groß oder nicht lesbar.
    无法完成操作，请重试。|Could not complete the action. Try again.|操作に失敗しました。もう一度お試しください。|작업을 완료하지 못했습니다. 다시 시도하세요.|No se pudo completar. Vuelve a intentarlo.|Échec de l’opération. Réessayez.|Vorgang fehlgeschlagen. Bitte erneut versuchen.
    请输入二维码名称。|Enter a name for the QR code.|QRコード名を入力してください。|QR 코드 이름을 입력하세요.|Escribe el nombre del código QR.|Saisissez le nom du code QR.|Gib einen Namen für den QR-Code ein.
    处理中…|Working…|処理中…|처리 중…|Procesando…|Traitement…|Wird verarbeitet…
    """;
}
