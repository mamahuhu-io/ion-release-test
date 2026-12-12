using System.Text;
using System.Text.Json;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;

static class SourceMessages
{
    static string? Message(ExpressionSyntax expression)
    {
        if (expression is LiteralExpressionSyntax literal && literal.IsKind(SyntaxKind.StringLiteralExpression))
            return literal.Token.ValueText;
        if (expression is not InterpolatedStringExpressionSyntax interpolated) return null;
        // Raw interpolated strings need separate brace/dollar-count handling.
        if (interpolated.StringStartToken.Text.Contains("\"\"\"")) return null;
        var result = new StringBuilder();
        int argument = 0;
        foreach (var content in interpolated.Contents)
        {
            if (content is InterpolatedStringTextSyntax text) result.Append(text.TextToken.ValueText);
            else if (content is InterpolationSyntax hole)
            {
                result.Append('{').Append(argument++);
                if (hole.AlignmentClause is {} alignment)
                    result.Append(',').Append(alignment.Value.ToString().Replace(" ", ""));
                if (hole.FormatClause is {} format) result.Append(':').Append(format.FormatStringToken.ValueText);
                result.Append('}');
            }
        }
        return result.ToString();
    }

    public static object Extract(string text, string path)
    {
        var tree = CSharpSyntaxTree.ParseText(text);
        var rows = new List<object>();
        var dynamic = new List<object>();
        foreach (var call in tree.GetRoot().DescendantNodes().OfType<InvocationExpressionSyntax>())
        {
            string name = call.Expression switch
            {
                IdentifierNameSyntax id => id.Identifier.ValueText,
                MemberAccessExpressionSyntax member => member.Name.Identifier.ValueText,
                _ => ""
            };
            bool bilingual = name is "L" or "T" or "Local" or "Legacy" or "F";
            bool keyed = name is "Text" or "Format" && call.Expression is MemberAccessExpressionSyntax access &&
                access.Expression.ToString().EndsWith("UILanguage", StringComparison.Ordinal);
            if (!bilingual && !keyed) continue;
            var args = call.ArgumentList.Arguments;
            if (args.Count < (bilingual ? 2 : 1)) continue;
            int line = tree.GetLineSpan(call.Span).StartLinePosition.Line + 1;
            if (keyed && args[0].Expression is ConditionalExpressionSyntax choice &&
                Message(choice.WhenTrue) is {} yes && Message(choice.WhenFalse) is {} no)
            {
                foreach (var selected in new[] { yes, no })
                    rows.Add(new { key = selected, kind = "key", english = selected, chinese = (string?)null, path, line });
                continue;
            }
            string? english = Message(args[bilingual ? 1 : 0].Expression);
            string? chinese = bilingual ? Message(args[0].Expression) : null;
            if (english == null || (bilingual && chinese == null))
            {
                // Forwarding helper declarations contain no authored message.
                if (bilingual && args[0].Expression is IdentifierNameSyntax && args[1].Expression is IdentifierNameSyntax &&
                    call.Parent is ArrowExpressionClauseSyntax { Parent: MethodDeclarationSyntax or LocalFunctionStatementSyntax })
                    continue;
                dynamic.Add(new { path, line, call = name });
                continue;
            }
            string kind = !bilingual ? "key" : name == "F" ? "format" : "legacy";
            string key = kind == "key" ? english : kind + "." + english;
            rows.Add(new { key, kind, english, chinese, path, line });
        }
        return new { rows, dynamic };
    }

    public static int Main(string[] args)
    {
        if (args.Length == 1 && args[0] == "--self-test")
        {
            // Compare the extracted template with the compiler's actual FormattableString.
            const string sample = "UILanguage.F($\"{{值}} {items.Count(x => x.Name == \"q\"):N0} {name,-8}\", $\"{{Value}} {items.Count(x => x.Name == \"q\"):N0} {name,-8}\");";
            using var output = JsonDocument.Parse(JsonSerializer.Serialize(Extract(sample, "fixture.cs")));
            var row = output.RootElement.GetProperty("rows")[0];
            int count = 2; string name = "test";
            FormattableString actual = $"{{Value}} {count:N0} {name,-8}";
            if (row.GetProperty("english").GetString() != actual.Format)
                throw new Exception("Extracted interpolation does not match compiler format");
            if (row.GetProperty("key").GetString() != "format." + actual.Format)
                throw new Exception("Wrong format resource key");
            const string conditional = "// L(\"not a call\", \"Not a message\")\nUILanguage.Text(ready ? \"language.saved\" : \"language.applied\");";
            using var selectors = JsonDocument.Parse(JsonSerializer.Serialize(Extract(conditional, "fixture.cs")));
            var keys = selectors.RootElement.GetProperty("rows").EnumerateArray().Select(x => x.GetProperty("key").GetString()).ToArray();
            if (!keys.SequenceEqual(new[] { "language.saved", "language.applied" }))
                throw new Exception("Conditional selectors or comment handling failed");
            using var unknown = JsonDocument.Parse(JsonSerializer.Serialize(Extract("UILanguage.Text(selected);", "fixture.cs")));
            if (unknown.RootElement.GetProperty("dynamic").GetArrayLength() != 1)
                throw new Exception("Unresolved selectors must require review");
            Console.WriteLine("C# localization extraction: interpolation, nested quotes, escaped braces, formatting, selectors and comments passed");
            return 0;
        }
        if (args.Length != 1) throw new ArgumentException("Expected repository path or --self-test");
        string root = Path.GetFullPath(args[0]);
        var results = new List<object>();
        foreach (var file in Directory.EnumerateFiles(Path.Combine(root, "windows"), "*.cs", SearchOption.AllDirectories).Order())
        {
            string relative = Path.GetRelativePath(root, file).Replace('\\', '/');
            var parts = relative.Split('/');
            if (parts.Any(p => p is "bin" or "obj" or "artifacts" or "Ion.Tests" or "tools") || Path.GetFileName(file).Contains("Acceptance")) continue;
            results.Add(Extract(File.ReadAllText(file), relative));
        }
        Console.WriteLine(JsonSerializer.Serialize(results));
        return 0;
    }
}
