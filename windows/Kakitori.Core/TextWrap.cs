using System.Globalization;
using System.Text;

namespace Kakitori.Core;

/// <summary>日本語は単語の間が空かないので、文字ごとに折り返す</summary>
public static class TextWrap
{
    /// <summary>折り返した末尾の <paramref name="count"/> 行</summary>
    /// <param name="width">1文字の幅</param>
    public static IReadOnlyList<string> LastLines(string text, float maximum, Func<string, float> width, int count)
    {
        var lines = new List<string>();
        var line = new StringBuilder();
        var used = 0f;
        var elements = StringInfo.GetTextElementEnumerator(text.ReplaceLineEndings(" "));
        while (elements.MoveNext())
        {
            var element = elements.GetTextElement();
            var next = width(element);
            if (used + next > maximum && line.Length > 0)
            {
                lines.Add(line.ToString());
                line.Clear();
                used = 0;
            }
            line.Append(element);
            used += next;
        }
        if (line.Length > 0) lines.Add(line.ToString());
        return lines.TakeLast(count).ToList();
    }
}
