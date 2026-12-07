using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Windows.Storage.Pickers;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SettingsWindow
{
    sealed record ProfileOption(string Id,string Name){public override string ToString()=>Name;}
    int profileRenderRevision;bool profileNarrow,profileDetails;
    readonly StackPanel profileOverview=new(){Spacing=8};
    readonly Button profileBack=new(){Content=L("返回配置列表","Back to profiles")};
    void ProfileMode(){profileOverview.Visibility=profileNarrow&&profileDetails?Visibility.Collapsed:Visibility.Visible;profileEditorHost.Visibility=profileNarrow&&!profileDetails?Visibility.Collapsed:Visibility.Visible;profileBack.Visibility=profileNarrow&&profileDetails?Visibility.Visible:Visibility.Collapsed;}

    ShellProfile? Profile=>draft.Profiles.FirstOrDefault(p=>p.Id==selectedProfile);
    void EditProfile(Func<ShellProfile,ShellProfile> edit)
    {
        if(binding||Profile is not{} current)return;var updated=edit(current);draft.Profiles=draft.Profiles.Select(p=>p.Id==current.Id?updated:p).ToArray();UpdateProfileLabels();Check();
    }
    void BuildProfiles(StackPanel group)
    {
        group.Children.Add(Text(L("程序、参数和目录仅影响新会话。正在使用的配置及默认项不能删除。","Programs, arguments and directories apply only to new sessions. Profiles in use or selected as default cannot be removed."),true));
        group.Children.Add(profileOverview);profileBack.Click+=(_,_)=>{profileDetails=false;ProfileMode();};group.Children.Add(profileBack);group.SizeChanged+=(_,_)=>{profileNarrow=layout.ActualWidth<800;ProfileMode();};
        profiles.IsItemClickEnabled=true;profiles.ItemClick+=(_,_)=>{profileDetails=true;ProfileMode();};
        defaultProfile.SelectedItem=null;RefreshDefault();defaultProfile.SelectionChanged+=DefaultChanged;
        Row(profileOverview,L("默认 Shell","Default shell"),L("新页签和本地分屏使用此配置。","Used for new tabs and local splits."),defaultProfile,"defaultProfile",()=>defaultProfile.SelectedItem=defaultProfile.Items.Cast<ProfileOption>().FirstOrDefault(p=>p.Id=="powershell")??defaultProfile.Items[0]);
        profileOverview.Children.Add(profiles);var add=Button(L("添加配置","Add profile"),AddProfile);var remove=Button(L("移除所选配置","Remove selected profile"),RemoveProfile);add.IsEnabled=remove.IsEnabled=!readOnly;profileOverview.Children.Add(Buttons(add,remove));
        var problem=Text("");fieldErrors["profiles"]=problem;group.Children.Add(problem);profileEditorHost.Content=profileEditor;group.Children.Add(profileEditorHost);profiles.SelectionChanged+=ProfileChanged;RefreshProfiles();
    }
    void DefaultChanged(object sender,SelectionChangedEventArgs e){if(binding||defaultProfile.SelectedItem is not ProfileOption choice)return;draft.DefaultProfile=choice.Id;Check();}
    void ProfileChanged(object sender,SelectionChangedEventArgs e){if(profiles.SelectedItem is not ListViewItem item)return;selectedProfile=(string)item.Tag;if(!binding)profileDetails=true;RenderProfile();ProfileMode();Check();}
    void RefreshDefault()
    {
        bool previous=binding;binding=true;defaultProfile.ItemsSource=draft.Profiles.Select(p=>new ProfileOption(p.Id,p.Name)).ToArray();defaultProfile.SelectedItem=defaultProfile.Items.Cast<ProfileOption>().FirstOrDefault(p=>p.Id==draft.DefaultProfile);binding=previous;
    }
    void RefreshProfiles()
    {
        bool previous=binding;binding=true;profiles.Items.Clear();foreach(var p in draft.Profiles)profiles.Items.Add(new ListViewItem{Tag=p.Id,Content=new TextBlock{Text=p.Name,TextWrapping=TextWrapping.Wrap}});
        selectedProfile=draft.Profiles.Any(p=>p.Id==selectedProfile)?selectedProfile:draft.Profiles.FirstOrDefault()?.Id;profiles.SelectedItem=profiles.Items.OfType<ListViewItem>().FirstOrDefault(i=>(string)i.Tag==selectedProfile);binding=previous;RefreshDefault();RenderProfile();
    }
    void UpdateProfileLabels(Dictionary<string,string>? errors=null)
    {
        foreach(var item in profiles.Items.OfType<ListViewItem>())if(item.Content is TextBlock text&&draft.Profiles.FirstOrDefault(p=>p.Id==(string)item.Tag) is{} p)text.Text=p.Name+(errors?.Keys.Any(k=>k.StartsWith("profile."+p.Id+".",StringComparison.Ordinal))==true?" · !":"");
        RefreshDefault();
    }
    void RenderProfile()
    {
        int revision=++profileRenderRevision;profileEditor.Children.Clear();foreach(var oldKey in fieldErrors.Keys.Where(k=>k.StartsWith("profile.",StringComparison.Ordinal)).ToArray())fieldErrors.Remove(oldKey);
        if(Profile is not{} p)return;profileEditorHost.IsEnabled=!readOnly&&!busy&&!presenting;
        var original=profileBaselines.GetValueOrDefault(p.Id,p);string key="profile."+p.Id;
        void Update(Func<ShellProfile,ShellProfile> edit){if(revision!=profileRenderRevision||selectedProfile!=p.Id)return;EditProfile(edit); }
        var name=new TextBox{Text=p.Name,MaxLength=64};name.TextChanged+=(_,_)=>Update(v=>v with{Name=name.Text});
        Row(profileEditor,L("名称","Name"),L("仅用于识别 Shell 配置，不改变已有页签名称。","Identifies the profile; existing tab names are unchanged."),name,key+".name",()=>name.Text=original.Name);
        var executable=new TextBox{Text=p.Executable};executable.TextChanged+=(_,_)=>Update(v=>v with{Executable=executable.Text});Row(profileEditor,L("程序","Program"),L("程序完整路径，不在这里执行。","Full executable path; browsing does not run it."),executable,key+".executable",()=>executable.Text=original.Executable);
        var browseExe=new Button{Content=L("选择程序…","Choose program…")};browseExe.Click+=async(_,_)=>await PickProfilePath(p.Id,false);profileEditor.Children.Add(browseExe);
        var directory=new TextBox{Text=p.Directory};directory.TextChanged+=(_,_)=>Update(v=>v with{Directory=directory.Text});Row(profileEditor,L("启动目录","Starting directory"),L("新会话的本机目录。","Local directory for new sessions."),directory,key+".directory",()=>directory.Text=original.Directory);
        var browseDir=new Button{Content=L("选择目录…","Choose folder…")};browseDir.Click+=async(_,_)=>await PickProfilePath(p.Id,true);profileEditor.Children.Add(browseDir);
        profileEditor.Children.Add(new TextBlock{Text=L("启动参数","Arguments"),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});profileEditor.Children.Add(Text(L("每行一个原始参数，不需要额外加引号或 JSON 转义。空参数会保留。","One literal argument per row. No extra quotes or JSON escaping. Empty arguments are preserved."),true));
        var arguments=new StackPanel{Spacing=8};profileEditor.Children.Add(arguments);
        int argumentRevision=0;
        void DrawArguments()
        {
            int version=++argumentRevision;arguments.Children.Clear();var current=draft.Profiles.Single(v=>v.Id==p.Id);
            for(int i=0;i<current.Arguments.Length;i++)
            {
                int index=i;var row=new Grid{ColumnSpacing=8};row.ColumnDefinitions.Add(new());row.ColumnDefinitions.Add(new(){Width=GridLength.Auto});var input=new TextBox{Text=current.Arguments[i],MaxLength=4000};AutomationProperties.SetName(input,global::Ion.Platform.UILanguage.F($"参数 {i+1}",$"Argument {i+1}"));AutomationProperties.SetAutomationId(input,key+".argument."+i);input.TextChanged+=(_,_)=>{if(version!=argumentRevision)return;Update(v=>{var a=(string[])v.Arguments.Clone();if(index>=a.Length)return v;a[index]=input.Text;return v with{Arguments=a};});};row.Children.Add(input);
                var remove=Button(L("移除","Remove"),()=>{EditProfile(v=>v with{Arguments=v.Arguments.Where((_,j)=>j!=index).ToArray()});DrawArguments();});Grid.SetColumn(remove,1);row.Children.Add(remove);arguments.Children.Add(row);
            }
        }
        DrawArguments();var argError=Text("");fieldErrors[key+".arguments"]=argError;profileEditor.Children.Add(argError);
        profileEditor.Children.Add(Buttons(Button(L("添加参数","Add argument"),()=>{if(Profile?.Arguments.Length>=128){Report(ValidationText("arguments"));return;}EditProfile(v=>v with{Arguments=v.Arguments.Append("").ToArray()});DrawArguments();}),Button(L("还原已保存参数","Restore saved arguments"),()=>{EditProfile(v=>v with{Arguments=(string[])original.Arguments.Clone()});DrawArguments();})));
    }
    void AddProfile()
    {
        if(readOnly||busy||presenting)return;if(draft.Profiles.Length>=16){Report(ValidationText("profile_count"));return;}var p=new ShellProfile{Name=L("Shell 配置 ","Shell profile ")+(draft.Profiles.Length+1)};draft.Profiles=draft.Profiles.Append(p).ToArray();profileBaselines[p.Id]=p;selectedProfile=p.Id;profileDetails=true;RefreshProfiles();ProfileMode();Check();
    }
    void RemoveProfile()
    {
        if(readOnly||busy||presenting||Profile is not{} p)return;
        if(draft.Profiles.Length<=1||p.Id==draft.DefaultProfile||usedProfiles().Contains(p.Id)){Report(L("请保留至少一个配置，不能移除默认项或当前会话使用的配置。","Keep at least one profile. The default and profiles used by live sessions cannot be removed."));return;}
        draft.Profiles=draft.Profiles.Where(v=>v.Id!=p.Id).ToArray();RefreshProfiles();Check();
    }
    async Task PickProfilePath(string id,bool directory)
    {
        if(readOnly||busy||presenting)return;presenting=true;pickerState(true);Check();profileEditorHost.IsEnabled=false;
        try
        {
            string? path=null;nint handle=WinRT.Interop.WindowNative.GetWindowHandle(window);
            if(directory){var picker=new FolderPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,handle);picker.FileTypeFilter.Add("*");path=(await picker.PickSingleFolderAsync())?.Path;}
            else{var picker=new FileOpenPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,handle);picker.FileTypeFilter.Add(".exe");picker.FileTypeFilter.Add(".com");path=(await picker.PickSingleFileAsync())?.Path;}
            if(path!=null&&!closed)draft.Profiles=draft.Profiles.Select(p=>p.Id==id?(directory?p with{Directory=path}:p with{Executable=path}):p).ToArray();
        }
        catch{Report(L("无法打开选择器；已保留编辑内容，可手动输入完整路径。","Could not open the picker. Edits are retained; enter the full path manually."));}
        finally{presenting=false;pickerState(false);if(!closed){RenderProfile();Check();}}
    }
    void BuildShortcuts(StackPanel group)
    {
        shortcutInputs.Clear();var names=new Dictionary<string,string>{{"newTab",L("新页签","New tab")},{"split",L("分屏","Split")},{"closePane",L("关闭窗格","Close pane")},{"nextTab",L("下个页签","Next tab")},{"settings",L("设置","Settings")},{"copy",L("复制选择","Copy selection")},{"paste",L("粘贴","Paste")}};
        foreach(var (id,value) in draft.Shortcuts)
        {
            var input=new TextBox{Text=value};shortcutInputs[id]=input;input.TextChanged+=(_,_)=>{if(binding)return;draft.Shortcuts[id]=input.Text.Trim();Check();};
            input.KeyDown+=(_,e)=>
            {
                bool Down(Windows.System.VirtualKey key)=>(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key)&Windows.UI.Core.CoreVirtualKeyStates.Down)!=0;
                if(Down(Windows.System.VirtualKey.Control)&&(e.Key==Windows.System.VirtualKey.Tab||e.Key is >=Windows.System.VirtualKey.A and <=Windows.System.VirtualKey.Z)){e.Handled=true;input.Text="Ctrl+"+(Down(Windows.System.VirtualKey.Shift)?"Shift+":"")+(Down(Windows.System.VirtualKey.Menu)?"Alt+":"")+(e.Key==Windows.System.VirtualKey.Tab?"Tab":e.Key.ToString());}
            };
            Row(group,names[id],L("聚焦后按组合键，或直接编辑。Ctrl+C/V 保留给终端。","Focus and press a chord, or edit it. Ctrl+C/V remain with the terminal."),input,"shortcut."+id,()=>input.Text=new AppSettings().Shortcuts[id]);
        }
    }
}
