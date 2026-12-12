using Ion.Platform;
using System.Text.Json;
using System.Text.Json.Nodes;

static class SettingsLanguageDefaultsChecks
{
    public static void Run()
    {
        string root=Path.Combine(Path.GetTempPath(),"ion-language-defaults-"+Guid.NewGuid().ToString("N"));
        int count=0;
        void Check(bool condition,string name){if(!condition)throw new Exception(name);count++;Console.WriteLine("PASS "+name);}
        try
        {
            var freshPaths=new AppPaths(Path.Combine(root,"fresh"));
            var fresh=new SettingsStore(freshPaths).Load();
            Check(fresh.Value.AutomaticallyCheckForUpdates,"fresh configuration enables metadata-only update checks");
            Check(fresh.Value.Language=="system"&&!File.Exists(freshPaths.Settings),"new configuration follows system without creating settings");
            Check(UILanguage.Resolve(fresh.Value.Language,["de-DE"])=="de","new configuration selects a supported system language");
            Check(UILanguage.Resolve(fresh.Value.Language,["xx-ZZ"])=="en-US","unsupported system language falls back to English");
            // The actual settings store is portable; use existing absolute paths instead of Windows shell paths.
            var baseline=new AppSettings{Profiles=[new(){Id="powershell",Executable=Environment.ProcessPath!,Directory=Path.GetTempPath()}]};
            var updateStore = new SettingsStore(new AppPaths(Path.Combine(root,"update-preferences")));
            updateStore.Save(baseline);
            var updateDraft = new SettingsDraft(baseline);
            updateDraft.AutomaticallyCheckForUpdates = false;
            Check(updateDraft.IsDirty && !updateDraft.Merge(baseline).AutomaticallyCheckForUpdates && baseline.AutomaticallyCheckForUpdates,"update preference is an independent editable draft");
            updateStore.SaveReviewed(updateDraft.Merge(baseline),updateStore.ReviewEdit(baseline));
            Check(!updateStore.Load().Value.AutomaticallyCheckForUpdates,"disabled update checks survive save and reload");
            foreach(int version in new[]{1,2})
            {
                var paths=new AppPaths(Path.Combine(root,"legacy-"+version));
                var doc=JsonSerializer.SerializeToNode(baseline with{Version=version},SettingsStore.Json)!.AsObject();
                doc.Remove("AutomaticallyCheckForUpdates");doc.Remove("Language");doc["FutureField"]="preserve me";
                string bytes=doc.ToJsonString();File.WriteAllText(paths.Settings,bytes);
                var store=new SettingsStore(paths);var loaded=store.Load();
                Check(loaded.Value.Language=="zh-CN"&&File.ReadAllText(paths.Settings)==bytes,"legacy v"+version+" retains implicit Chinese without rewriting bytes");
                Check(store.ReadForReload(loaded.Value).Value.Language=="zh-CN","settings reload preserves legacy language v"+version);
                store.SaveRuntime(loaded.Value with{Language="system",SftpPanelWidth=420});
                Check(store.Load().Value.Language=="zh-CN"&&JsonNode.Parse(File.ReadAllText(paths.Settings))!["FutureField"]!.GetValue<string>()=="preserve me","workspace autosave preserves legacy language and unknown fields v"+version);
                File.WriteAllText(paths.Settings,bytes);loaded=store.Load();
                var review=store.ReviewEdit(loaded.Value);
                store.SaveReviewed(loaded.Value with{Language="system",Appearance=loaded.Value.Appearance with{FontSize=19}},review);
                Check(store.Load().Value.Language=="zh-CN"&&store.Load().Value.Appearance.FontSize==19,"reviewed settings save preserves legacy language v"+version);
                store.SaveLanguage("system",loaded.Value);
                Check(store.Load().Value.Language=="system","legacy user can explicitly opt into system language v"+version);
            }
            foreach(string language in new[]{"zh-CN","en-US","ja","system"})
            {
                var paths=new AppPaths(Path.Combine(root,"explicit-"+language));
                var doc=JsonSerializer.SerializeToNode(baseline with{Language=language},SettingsStore.Json)!.AsObject();
                string bytes=doc.ToJsonString();File.WriteAllText(paths.Settings,bytes);
                var store=new SettingsStore(paths);var loaded=store.Load();
                Check(loaded.Value.Language==language&&File.ReadAllText(paths.Settings)==bytes,"existing explicit preference retained: "+language);
                store.SaveRuntime(loaded.Value with{Language="fr"});
                Check(store.Load().Value.Language==language,"autosave retains explicit preference: "+language);
            }
            var mixedPaths=new AppPaths(Path.Combine(root,"case-insensitive"));
            var mixed=JsonSerializer.SerializeToNode(baseline,SettingsStore.Json)!.AsObject();mixed.Remove("Language");mixed["language"]="ja";File.WriteAllText(mixedPaths.Settings,mixed.ToJsonString());
            Check(new SettingsStore(mixedPaths).Load().Value.Language=="ja","case-insensitive saved language is an explicit preference");
            var layout = new WorkspaceState { Profiles = ["powershell", "cmd", "powershell"], ActivePane = 2, Direction = "rows", Title = "Local work", AutomaticTitle = false };
            var local = layout.LocalOnly([false, true, false])!;
            Check(local.Profiles.SequenceEqual(new[] { "powershell", "powershell" }) && local.ActivePane == 1 && local.Direction == "rows" && local.Title == layout.Title && local.AutomaticTitle == false, "mixed workspace preserves local panes and active identity");
            Check((layout with { ActivePane = 1 }).LocalOnly([false, true, false])!.ActivePane == 0, "remote active pane selects a retained local neighbor");
            Check(layout.LocalOnly([true, true, true]) == null, "remote-only workspace is not automatically reconnected");
            Check(layout.LocalOnly([false, false, false]) == layout, "local-only workspace remains unchanged");
            Console.WriteLine("LANGUAGE_DEFAULT_CHECKS="+count);
        }
        finally{if(Directory.Exists(root))Directory.Delete(root,true);}
    }
}
