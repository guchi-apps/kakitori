using System.Text;

namespace Kakitori.Core;

/// <summary>何も選ばずにコピーして、カーソルの行が入ったクリップボードを、エディタが付ける目印で見分ける</summary>
public static class LineCopy
{
    /// <summary>Chromium・Electron のアプリが独自の形式をまとめて入れる場所。VS Code はここに印を書く</summary>
    public const string ChromiumCustomData = "Chromium Web Custom MIME Data Format";

    /// <summary>Visual Studio と Scintilla（Notepad++ など）が、行のコピーにだけ付ける形式</summary>
    private static readonly string[] Formats = ["VisualStudioEditorOperationsLineCutCopyClipboardTag", "MSDEVLineSelect"];

    public static bool IsWholeLine(IEnumerable<string> formats, byte[]? chromiumData) =>
        formats.Any(format => Formats.Contains(format))
        || (chromiumData is not null
            && Encoding.Unicode.GetString(chromiumData).Contains("\"isFromEmptySelection\":true"));
}
