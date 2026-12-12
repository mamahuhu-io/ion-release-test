using Ion.Platform;
using System.Text.Json.Nodes;

static class LocalizationChecks
{
    public static void Run(string root)
    {
        if(Directory.Exists(root))throw new Exception("Fresh localization directory required");
        int count=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);count++;Console.WriteLine("PASS "+label);}
        void Reject(Action action,string label){try{action();}catch(Exception e)when(e is IOException or InvalidOperationException or UnauthorizedAccessException or System.Text.Json.JsonException){Check(true,label);return;}throw new Exception(label);}
        SettingsLanguageDefaultsChecks.Run();
        string original=UILanguage.Current;
        try
        {
            Check(UILanguage.Supported.Count==10,"ten concrete language identities");
            foreach(var pair in new[]{("zh-Hans","zh-CN"),("zh_CN","zh-CN"),("en","en-US"),("en-GB","en-US"),("zh-TW","zh-Hant"),("zh_HK","zh-Hant"),("pt-PT","pt-BR"),("JA-jp","ja")})Check(UILanguage.Normalize(pair.Item1)==pair.Item2,"legacy/OS mapping "+pair.Item1);
            Check(UILanguage.Resolve("system",["xx-ZZ","zh-HK","en"])=="zh-Hant","system chooses first supported OS language");
            Check(UILanguage.Resolve("system",["xx-ZZ"])=="en-US","unsupported system language falls back to English");
            Check(UILanguage.Normalize("xx")=="en-US"&&!UILanguage.IsKnown("zh-\nCN"),"unknown and malformed preferences are safe");
            var english=UILanguage.Catalog("en");
            foreach(var language in UILanguage.Supported)
            {
                var catalog=UILanguage.Catalog(language.Id);
                Check(catalog.Count==english.Count&&english.Keys.All(catalog.ContainsKey)&&catalog.Values.All(v=>!string.IsNullOrWhiteSpace(v)),"resource catalog coverage "+language.Id);
                Check(UILanguage.Legacy("重启并更新", "Restart and update", language.Id) == catalog["legacy.Restart and update"], "update action uses selected catalog " + language.Id);
                Check(UILanguage.Legacy("此构建不支持在线更新。", "Online updates are unavailable in this build.", language.Id) == catalog["legacy.Online updates are unavailable in this build."], "unconfigured update status uses selected catalog " + language.Id);
                Check(UILanguage.Legacy("信任高亮扩展？", "Trust this highlighter?", language.Id) == catalog["legacy.Trust this highlighter?"], "extension trust uses selected catalog " + language.Id);
                Check(UILanguage.F($"{3} 种语言", $"{3} languages", language.Id) == string.Format(System.Globalization.CultureInfo.CurrentCulture, catalog["format.{0} languages"], 3), "highlighter count uses selected format " + language.Id);
                Check(english.All(pair=>UILanguage.Placeholders(pair.Value).SequenceEqual(UILanguage.Placeholders(catalog[pair.Key]))),"resource placeholders "+language.Id);
                var templates=catalog.Where(pair=>pair.Key.StartsWith("format.",StringComparison.Ordinal)).ToArray();
                Check(templates.Length>0 && templates.All(pair=>
                    System.Text.CompositeFormat.Parse(pair.Value).MinimumArgumentCount ==
                    System.Text.CompositeFormat.Parse(english[pair.Key]).MinimumArgumentCount),
                    "formatted messages compile in "+language.Id);
                const string alias="QA host {0} 中文";
                Check(new SSHConnectionIssue("dns",alias).Message(language.Id).Contains(alias,StringComparison.Ordinal),
                    "localized SSH messages preserve literal arguments in "+language.Id);
                Check(UILanguage.Text("missing.future.key",language.Id)=="missing.future.key","missing key safe fallback "+language.Id);
            }
            UILanguage.Current="ja";Check(UILanguage.L("取消","Cancel")=="キャンセル"&&UILanguage.L("任意用户内容","Unconverted Windows message")=="Unconverted Windows message","legacy bridge uses seed or English without translating user text");
            UILanguage.Current="en-US";Check(UILanguage.Format("language.target","{user value}").Contains("{user value}"),"format arguments are data, not executable templates");
            var paths=new AppPaths(root);var store=new SettingsStore(paths);var initial=store.Load().Value with{Language="en-US",Appearance=new(){FontSize=18},SftpPanelWidth=420,
                Profiles=[new(){Id="powershell",Executable=Environment.ProcessPath!,Directory=Path.GetTempPath()}]};store.Save(initial);
            var document=JsonNode.Parse(File.ReadAllText(paths.Settings))!.AsObject();document["FutureField"]=new JsonObject{["preserve"]="USER VALUE"};File.WriteAllText(paths.Settings,document.ToJsonString());
            var before=JsonNode.Parse(File.ReadAllText(paths.Settings))!.AsObject();var preference=new UILanguagePreferences(store,()=>initial);var staleDraft=initial with{Appearance=new(){FontSize=27},SftpPanelWidth=600};
            preference.Select("ja");var after=JsonNode.Parse(File.ReadAllText(paths.Settings))!.AsObject();var savedLanguage=after["Language"]!.GetValue<string>();after["Language"]=before["Language"]!.DeepClone();
            Check(savedLanguage=="ja"&&JsonNode.DeepEquals(before,after),"language-only patch preserves every other persisted field including unknown values");
            Check(preference.RequiresReopen&&preference.RunningLanguage=="en-US"&&UILanguage.Current=="en-US","preference target does not change captured running language");
            Check(store.Load().Value.Appearance.FontSize==18&&store.Load().Value.SftpPanelWidth==420,"language save never applies settings drafts");
            store.Save(staleDraft);var merged=store.Load().Value;Check(merged.Language=="ja"&&merged.Appearance.FontSize==27&&merged.SftpPanelWidth==600,"later draft/autosave preserves independent language");
            var externalStore=new SettingsStore(paths);externalStore.Load();externalStore.SaveLanguage("fr",merged);store.Save(initial);Check(store.Load().Value.Language=="fr","stale store autosave keeps newest external language preference");
            preference.Select("en");Check(!preference.RequiresReopen&&preference.Selection=="en-US","returning to running language clears pending reopen");
            preference.Select("zh-Hant");var reopened=new UILanguagePreferences(new SettingsStore(paths),()=>new SettingsStore(paths).Load().Value);Check(reopened.RunningLanguage=="zh-Hant"&&!reopened.RequiresReopen,"reopened app resolves saved language without pending state");
            var unknown=JsonNode.Parse(File.ReadAllText(paths.Settings))!.AsObject();unknown["Language"]="unavailable";unknown["Appearance"]!["FontSize"]=22;File.WriteAllText(paths.Settings,unknown.ToJsonString());string unknownBytes=File.ReadAllText(paths.Settings);var fallback=new SettingsStore(paths).Load();Check(fallback.Value.Language=="en-US"&&fallback.Value.Appearance.FontSize==22&&fallback.Warning!=null&&File.ReadAllText(paths.Settings)==unknownBytes,"unknown language retains all valid settings and does not rewrite original");
            if(OperatingSystem.IsWindows())
            {
                string retained=File.ReadAllText(paths.Settings);string selected=preference.Selection;
                using(var held=new FileStream(paths.Settings,FileMode.Open,FileAccess.Read,FileShare.Read))
                {Reject(()=>preference.Select("de"),"atomic replace failure rejects language update");Check(preference.Selection==selected&&File.ReadAllText(paths.Settings)==retained,"failed atomic replace retains file and preference");}
                Check(!Directory.GetFiles(root,"settings.json.*.tmp").Any(),"failed language write cleans its temporary file");
                preference.Select("de");Check(preference.Selection=="de"&&File.ReadAllText(paths.Settings+".bak")==retained,"retry succeeds and keeps exact previous settings backup");
                preference.Select("zh-Hant");
            }
            File.WriteAllText(paths.Settings,"{\"Version\":99,\"Language\":\"en-US\"}");string future=File.ReadAllText(paths.Settings);Reject(()=>preference.Select("de"),"future file blocks language-only write");Check(preference.Selection=="zh-Hant"&&File.ReadAllText(paths.Settings)==future,"failed language save retains selection and future bytes");Reject(()=>store.Save(initial),"failed future-language update cannot enable ordinary overwrite");
            var corruptPaths=new AppPaths(Path.Combine(root,"corrupt"));File.WriteAllText(corruptPaths.Settings,"{bad");var corruptStore=new SettingsStore(corruptPaths);Reject(()=>corruptStore.SaveLanguage("ja",initial),"language patch rejects corrupt file");Check(File.ReadAllText(corruptPaths.Settings)=="{bad","corrupt bytes retained");
            var freshPaths=new AppPaths(Path.Combine(root,"fresh"));var freshStore=new SettingsStore(freshPaths);freshStore.SaveLanguage("system",initial);Check(freshStore.Load().Value.Language=="system"&&freshStore.Load().Value.Appearance.FontSize==18,"first language save creates valid baseline without a separate preference file");
            Console.WriteLine("LOCALIZATION_CHECKS="+count);
        }
        finally{UILanguage.Current=original;}
    }
}
