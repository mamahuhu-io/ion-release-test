using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation;
using Windows.Storage.Pickers;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SettingsWindow
{
    readonly Window window=new(){Title=L("Ion 设置","Ion settings")};
    readonly Grid surface=new(),body=new(){Padding=new Thickness(14),RowSpacing=14},layout=new(){ColumnSpacing=24};
    readonly ListView navigation=new(){SelectionMode=ListViewSelectionMode.Single,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly ComboBox compact=new(){HorizontalAlignment=HorizontalAlignment.Stretch};
    readonly ContentControl host=new(){HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch};
    readonly Grid footer=new();
    readonly TextBlock status=new(){TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true};
    readonly ScrollViewer statusArea=new(){MaxHeight=96,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    readonly Button save=new(){Content=L("保存并应用","Save and apply")},reset=new(){Content=L("重置本分区…","Reset section…")},reload=new(){Content=L("重新载入…","Reload…")};
    readonly SFTPTransferWindowChrome chrome;
    readonly Func<AppSettings> live;readonly Func<IEnumerable<string>> usedProfiles;readonly Func<SettingsDraft,SettingsEditReview,AppSettings> commit;readonly Func<AppSettings> reloadSettings;
    readonly SettingsStore store;readonly UILanguagePreferences language;readonly AppPaths paths;readonly Action closedCallback;readonly Action<bool> pickerState;
    readonly Action openSSH,openVault;
    readonly bool readOnly;
    readonly TaskCompletionSource closedSignal=new(TaskCreationOptions.RunContinuationsAsynchronously),loadedSignal=new(TaskCreationOptions.RunContinuationsAsynchronously);
    readonly Dictionary<string,TextBlock> fieldErrors=new();
    SettingsDraft draft;SettingsEditReview? review;AppSettings baseline;
    readonly Dictionary<string,ShellProfile> profileBaselines=new();
    readonly List<FrameworkElement> pages=[];
    bool binding,busy,presenting,closed,forceClose,conflict;
    int section;string? cleanFeedback;
    readonly NumberBox fontSize=new(){Minimum=10,Maximum=32,SpinButtonPlacementMode=NumberBoxSpinButtonPlacementMode.Compact};
    readonly ComboBox font=new(),defaultProfile=new();
    HashSet<string> availableFonts=new(StringComparer.OrdinalIgnoreCase);
    readonly CheckBox automaticUpdates=new(){Content=L("启动后自动检查更新","Check for updates after launch")};
    readonly CheckBox restore=new(){Content=L("启动时恢复布局","Restore layout at launch")};
    TerminalThemePicker theme=null!;
    readonly ComboBox languagePicker=new();readonly TextBlock languageStatus=new(){TextWrapping=TextWrapping.Wrap};
    readonly Dictionary<string,TextBox> shortcutInputs=new();
    readonly ListView profiles=new(){MaxHeight=180,SelectionMode=ListViewSelectionMode.Single,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly StackPanel profileEditor=new(){Spacing=8};
    readonly ContentControl profileEditorHost=new(){HorizontalContentAlignment=HorizontalAlignment.Stretch};
    string? selectedProfile;
    internal Window NativeWindow=>window;
    internal bool BlocksAppClose=>busy||presenting||draft.IsDirty;
    internal bool IsDirty=>draft.IsDirty;
    internal Task Completion=>closedSignal.Task;
    internal ComboBox LanguagePicker=>languagePicker;
    internal TextBlock LanguageStatus=>languageStatus;
    internal NumberBox FontSizeControl=>fontSize;
    internal Action<ContentDialog>? DialogObserver;
    public SettingsWindow(Window owner,SettingsStore store,AppPaths paths,UILanguagePreferences language,Func<AppSettings> live,Func<IEnumerable<string>> usedProfiles,Func<SettingsDraft,SettingsEditReview,AppSettings> commit,Func<AppSettings> reloadSettings,bool readOnly,Action<bool> pickerState,Action openSSH,Action openVault,Action onClosed)
    {
        this.store=store;this.paths=paths;this.language=language;this.live=live;this.usedProfiles=usedProfiles;this.commit=commit;this.reloadSettings=reloadSettings;this.readOnly=readOnly;this.pickerState=pickerState;this.openSSH=openSSH;this.openVault=openVault;closedCallback=onClosed;
        baseline=live();draft=new(baseline);if(!readOnly)try{review=store.ReviewEdit(baseline);}catch{conflict=true;}ResetBaselines();
        body.RowDefinitions.Add(new());body.RowDefinitions.Add(new(){Height=GridLength.Auto});layout.ColumnDefinitions.Add(new(){Width=new GridLength(180)});layout.ColumnDefinitions.Add(new());layout.RowDefinitions.Add(new(){Height=GridLength.Auto});layout.RowDefinitions.Add(new());
        string[] labels=[L("通用","General"),L("外观","Appearance"),L("终端","Terminal"),L("高级","Advanced")];string[] icons=["\uE713","\uE790","\uE756","\uE9D9"];
        for(int i=0;i<labels.Length;i++){var row=new StackPanel{Orientation=Orientation.Horizontal,Spacing=12};row.Children.Add(new FontIcon{Glyph=icons[i],FontSize=16});row.Children.Add(new TextBlock{Text=labels[i],MaxWidth=122,TextWrapping=TextWrapping.Wrap});navigation.Items.Add(new ListViewItem{Content=row});}
        compact.ItemsSource=labels;Grid.SetColumnSpan(compact,2);layout.Children.Add(compact);Grid.SetRow(navigation,1);layout.Children.Add(navigation);Grid.SetColumn(host,1);Grid.SetRow(host,1);layout.Children.Add(host);body.Children.Add(layout);
        footer.RowDefinitions.Add(new(){Height=GridLength.Auto});footer.RowDefinitions.Add(new(){Height=GridLength.Auto});statusArea.Content=status;footer.Children.Add(statusArea);
        var actions=new Grid{ColumnSpacing=10};actions.ColumnDefinitions.Add(new());actions.ColumnDefinitions.Add(new(){Width=GridLength.Auto});var left=new FlowPanel{Spacing=8};left.Children.Add(reset);left.Children.Add(reload);actions.Children.Add(left);Grid.SetColumn(save,1);actions.Children.Add(save);Grid.SetRow(actions,1);footer.Children.Add(actions);Grid.SetRow(footer,1);body.Children.Add(footer);save.Style=(Style)Application.Current.Resources["AccentButtonStyle"];
        status.RegisterPropertyChangedCallback(TextBlock.TextProperty,(_,_)=>{statusArea.Visibility=status.Text.Length>0?Visibility.Visible:Visibility.Collapsed;footer.RowSpacing=status.Text.Length>0?8:0;});statusArea.Visibility=Visibility.Collapsed;AccessibleUI.Status(status,L("设置操作结果","Settings result"));
        navigation.SelectionChanged+=(_,_)=>Select(navigation.SelectedIndex);compact.SelectionChanged+=(_,_)=>Select(compact.SelectedIndex);
        layout.SizeChanged+=(_,_)=>{bool narrow=layout.ActualWidth<800;compact.Visibility=narrow?Visibility.Visible:Visibility.Collapsed;navigation.Visibility=narrow?Visibility.Collapsed:Visibility.Visible;layout.ColumnDefinitions[0].Width=new GridLength(narrow?0:180);layout.ColumnSpacing=narrow?0:24;Grid.SetColumn(host,narrow?0:1);Grid.SetColumnSpan(host,narrow?2:1);};
        fontSize.ValidationMode=NumberBoxValidationMode.Disabled;
        fontSize.RegisterPropertyChangedCallback(NumberBox.TextProperty,(_,_)=>{if(binding)return;double value=double.TryParse(fontSize.Text,System.Globalization.NumberStyles.Float,System.Globalization.CultureInfo.CurrentCulture,out var number)?number:double.NaN;draft.Appearance=draft.Appearance with{FontSize=value};theme.ConfigurePreview(draft.Appearance.FontFamily,value);Check();});
        save.Click+=async(_,_)=>await Save();reset.Click+=async(_,_)=>await ResetSection();reload.Click+=async(_,_)=>await Reload();
        body.KeyDown+=async(_,e)=>{if(e.Handled)return;if(e.Key==Windows.System.VirtualKey.Escape){e.Handled=true;await RequestClose();}else if(e.Key==Windows.System.VirtualKey.S&&(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)&Windows.UI.Core.CoreVirtualKeyStates.Down)!=0){e.Handled=true;await Save();}else if(e.Key==Windows.System.VirtualKey.Enter&&Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(surface.XamlRoot) is TextBox text&&AutomationProperties.GetAutomationId(text).Length>0){e.Handled=true;await Save();}};
        chrome=new(window,owner,surface,body,L("Ion 设置","Ion settings"),1000,720,760,520);
        window.AppWindow.Closing+=(sender,e)=>{if(!forceClose){e.Cancel=true;_ = RequestClose();}};
        window.Closed+=(_,_)=>{closed=true;chrome.Dispose();closedSignal.TrySetResult();closedCallback();};body.Loaded+=(_,_)=>loadedSignal.TrySetResult();
        AutomationProperties.SetName(navigation,L("设置分区","Settings sections"));AutomationProperties.SetName(compact,L("设置分区","Settings sections"));
        Build();Select(0);Check();if(readOnly)Report(L("当前配置只读，原文件保留。","Settings are read-only. The original file is retained."));else if(conflict)Report(L("配置已在其他位置修改或无法安全读取，请重新载入或检查文件。","Settings changed elsewhere or cannot be read safely. Reload or check the file."));
    }
    internal async Task Show(){chrome.Place();chrome.BeforeShow();window.Activate();if(!body.IsLoaded)await loadedSignal.Task;}
    internal void Activate()=>window.Activate();
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes)=>chrome.ApplyTheme(source,brushes);
    internal void ClosePermanently(){forceClose=true;window.Close();}
    void Report(string value){if(!closed)status.Text=value;}
    void Select(int index){if(index<0||index>=pages.Count)return;bool changed=section!=index||!ReferenceEquals(host.Content,pages[index]);section=index;navigation.SelectedIndex=index;compact.SelectedIndex=index;host.Content=pages[index];if(changed)((ScrollViewer)pages[index]).ChangeView(null,0,null,true);reset.Visibility=index==3?Visibility.Collapsed:Visibility.Visible;reset.Content=index==2?L("重置终端偏好…","Reset terminal preferences…"):L("重置本分区…","Reset section…");}
    void ResetBaselines(){profileBaselines.Clear();foreach(var p in baseline.Profiles)profileBaselines[p.Id]=p with{Arguments=(string[])p.Arguments.Clone()};}
    Button Button(string title,Action action){var b=new Button{Content=title};AccessibleUI.Prepare(b);b.Click+=(_,_)=>action();return b;}
    static TextBlock Text(string text,bool secondary=false)=>new(){Text=text,TextWrapping=TextWrapping.Wrap,Opacity=secondary?.7:1};
    static FlowPanel Buttons(params Button[] buttons){var p=new FlowPanel{Spacing=8};foreach(var b in buttons)p.Children.Add(b);return p;}
    StackPanel Group(StackPanel page,string title)
    {
        var group=new StackPanel{Spacing=2,Padding=new Thickness(16,2,16,2)};page.Children.Add(new StackPanel{Spacing=8,Children={new TextBlock{Text=title,FontSize=14,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold,Opacity=.75},FormSections.Card(group)}});return group;
    }
    void Row(StackPanel group,string title,string detail,FrameworkElement control,string? key=null,Action? resetValue=null)
    {
        var row=new Grid{ColumnSpacing=24,Padding=new Thickness(0,12,0,12)};row.ColumnDefinitions.Add(new());row.ColumnDefinitions.Add(new(){Width=new GridLength(300)});row.RowDefinitions.Add(new(){Height=GridLength.Auto});row.RowDefinitions.Add(new(){Height=GridLength.Auto});
        var labels=new StackPanel{Spacing=4,Children={new TextBlock{Text=title,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold,TextWrapping=TextWrapping.Wrap},Text(detail,true)}};
        var editor=new StackPanel{Spacing=4};if(control is Control c)AutomationProperties.SetName(c,title);if(key!=null){AutomationProperties.SetAutomationId(control,key);if(control is Control editable)editable.IsEnabled=!readOnly;}editor.Children.Add(control);
        if(key!=null){var error=Text("");error.Visibility=Visibility.Collapsed;fieldErrors[key]=error;editor.Children.Add(error);}
        if(resetValue!=null){var b=Button(L("重置","Reset"),resetValue);b.IsEnabled=!readOnly;b.HorizontalAlignment=HorizontalAlignment.Right;editor.Children.Add(b);}
        Grid.SetColumn(editor,1);row.Children.Add(labels);row.Children.Add(editor);
        row.SizeChanged+=(_,_)=>{bool narrow=row.ActualWidth<580;row.ColumnDefinitions[1].Width=narrow?new GridLength(0):new GridLength(300);Grid.SetColumn(editor,narrow?0:1);Grid.SetRow(editor,narrow?1:0);Grid.SetColumnSpan(labels,narrow?2:1);Grid.SetColumnSpan(editor,narrow?2:1);row.RowSpacing=narrow?8:0;};group.Children.Add(row);
    }
    void Build()
    {
        binding=true;fieldErrors.Clear();pages.Clear();preferenceBindings.Clear();
        try{availableFonts=new(Ion.NativeBridge.Renderer.Fonts(),StringComparer.OrdinalIgnoreCase);font.ItemsSource=availableFonts.Append(draft.Appearance.FontFamily).Distinct().OrderBy(n=>n).ToArray();}catch{availableFonts=new(new[]{"Consolas"},StringComparer.OrdinalIgnoreCase);font.ItemsSource=new[]{draft.Appearance.FontFamily,"Consolas"}.Distinct().ToArray();}
        StackPanel Page(string title){var p=new StackPanel{Spacing=24,Padding=new Thickness(8,0,12,16)};p.Children.Add(new TextBlock{Text=title,FontSize=24,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});pages.Add(new ScrollViewer{Content=p,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(0,0,4,0)});return p;}
        var general=Page(L("通用","General"));BuildLanguage(Group(general,L("应用语言","Application language")));
        automaticUpdates.IsChecked=draft.AutomaticallyCheckForUpdates;
        automaticUpdates.Checked+=(_,_)=>{if(!binding){draft.AutomaticallyCheckForUpdates=true;Check();}};
        automaticUpdates.Unchecked+=(_,_)=>{if(!binding){draft.AutomaticallyCheckForUpdates=false;Check();}};
        Row(Group(general,L("软件更新","Software updates")),L("自动检查","Automatic checks"),L("只检查版本并提示；下载和重启安装由你确认。","Checks and notifies only; downloading and restarting require your confirmation."),automaticUpdates,"automaticUpdates",()=>automaticUpdates.IsChecked=true);
        restore.IsChecked=draft.RestoreWorkspace;restore.Checked+=RestoreChanged;restore.Unchecked+=RestoreChanged;
        Row(Group(general,L("启动与恢复","Startup and restore")),L("恢复布局","Restore layout"),L("下次启动恢复本地布局并重新启动 Shell，不恢复运行中的进程；SSH 需解锁后重连。","Restores local layout with new shells at next launch, not running processes. Unlock to reconnect SSH."),restore,"restore",()=>restore.IsChecked=true);
        BuildHighlighter(Group(general,L("文件预览","File preview")));
        var appearance=Page(L("外观","Appearance"));theme=new(draft.Appearance){IsHitTestVisible=!readOnly};theme.Changed+=()=>{if(binding)return;draft.Appearance=draft.Appearance with{TerminalThemeId=theme.SelectedId,Theme="terminal"};Check();};appearance.Children.Add(FormSections.Card(new StackPanel{Padding=new Thickness(16),Spacing=8,Children={Text(L("终端预览与配色","Terminal preview and colors")),new ContentControl{Content=theme,IsEnabled=!readOnly,HorizontalContentAlignment=HorizontalAlignment.Stretch}}}));
        var fonts=Group(appearance,L("配色与字体","Colors and fonts"));font.SelectedItem=draft.Appearance.FontFamily;font.SelectionChanged+=FontChanged;fontSize.Value=draft.Appearance.FontSize;fontSize.ValueChanged+=SizeChanged;
        Row(fonts,L("字体","Font"),L("当前支持的等宽字体；须已安装。","Supported monospace fonts; must be installed."),font,"font",()=>font.SelectedItem=new Appearance().FontFamily);
        Row(fonts,L("字号","Font size"),L("10–32，保存后应用。预览不改变现有会话。","10–32. Applies after saving; preview leaves sessions unchanged."),fontSize,"fontSize",()=>fontSize.Value=16);
        Group(appearance,L("窗口样式","Window style")).Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(L("应用界面跟随终端配色主题。","The application follows the terminal color theme."),true)});
        var terminal=Page(L("终端","Terminal"));BuildProfiles(Group(terminal,L("Shell 配置","Shell profiles")));BuildShortcuts(Group(terminal,L("快捷键","Shortcuts")));
        var sessions=Group(terminal,L("会话与工作目录","Sessions and working directory"));sessions.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(L("目录继承与关闭策略在下方配置。文件任务仍保留必要保护。","Directory inheritance and close policy are configured below. File tasks retain required protection."),true)});
        BuildPreferences(general,appearance,terminal);
        BuildAdvanced(Page(L("高级","Advanced")));
        binding=false;theme.ConfigurePreview(draft.Appearance.FontFamily,draft.Appearance.FontSize);Select(section);
    }
    void RestoreChanged(object sender,RoutedEventArgs e){if(binding)return;draft.RestoreWorkspace=restore.IsChecked==true;Check();}
    void FontChanged(object sender,SelectionChangedEventArgs e){if(binding||font.SelectedItem is not string value)return;draft.Appearance=draft.Appearance with{FontFamily=value};theme.ConfigurePreview(value,fontSize.Value);Check();}
    void SizeChanged(NumberBox sender,NumberBoxValueChangedEventArgs e){if(binding)return;draft.Appearance=draft.Appearance with{FontSize=sender.Value};theme.ConfigurePreview(draft.Appearance.FontFamily,sender.Value);Check();}
    void BuildLanguage(StackPanel group)
    {
        var choices=new[]{new App.SettingChoice("system",UILanguage.Text("language.system"))}.Concat(UILanguage.Supported.Select(l=>new App.SettingChoice(l.Id,l.NativeName))).ToArray();
        languagePicker.ItemsSource=choices;languagePicker.SelectedItem=choices.Single(l=>l.Value==language.Selection);languagePicker.IsEnabled=!readOnly;
        Row(group,UILanguage.Text("language.label"),UILanguage.Text("language.automatic"),languagePicker,"language");group.Children.Add(new Border{Padding=new Thickness(0,0,0,12),Child=languageStatus});LanguageState();
        languagePicker.SelectionChanged+=LanguageChanged;
    }
    void LanguageState()=>languageStatus.Text=UILanguage.Text("language.current")+": "+UILanguage.NativeName(language.RunningLanguage)+"\n"+UILanguage.Text("language.selected")+": "+(language.Selection=="system"?UILanguage.Text("language.system")+" · ":"")+UILanguage.NativeName(language.TargetLanguage)+"\n"+UILanguage.Text(language.RequiresReopen?"language.saved":"language.applied");
    void LanguageChanged(object sender,SelectionChangedEventArgs e)
    {
        if(binding||languagePicker.SelectedItem is not App.SettingChoice choice)return;
        try{language.Select(choice.Value);LanguageState();}catch{binding=true;languagePicker.SelectedItem=languagePicker.Items.Cast<App.SettingChoice>().Single(l=>l.Value==language.Selection);binding=false;languageStatus.Text=UILanguage.Text("language.failed");}
    }
    Dictionary<string,string> Check()
    {
        var errors=draft.Validate(live(),usedProfiles());if(!availableFonts.Contains(draft.Appearance.FontFamily))errors["font"]="font_unavailable";if(errors.Count>0||draft.IsDirty)cleanFeedback=null;
        foreach(var (key,text) in fieldErrors){text.Text=errors.TryGetValue(key,out var code)?ValidationText(code):"";text.Visibility=text.Text.Length>0?Visibility.Visible:Visibility.Collapsed;}
        UpdateProfileLabels(errors);host.IsEnabled=!busy&&!presenting;navigation.IsEnabled=compact.IsEnabled=!busy&&!presenting;
        save.IsEnabled=!readOnly&&!busy&&!presenting&&!conflict&&draft.IsDirty&&errors.Count==0;reset.IsEnabled=!readOnly&&!busy&&!presenting;reload.IsEnabled=!busy&&!presenting;
        if(!readOnly&&!busy&&!conflict)Report(errors.Count>0?L("请修正标注的字段；其他分区的草稿仍保留。","Fix the highlighted fields; drafts in other sections are retained."):draft.IsDirty?L("有未保存修改。语言偏好已单独保存。","Unsaved changes. Language preferences are saved separately."):cleanFeedback??"");
        return errors;
    }
    static string ValidationText(string code)=>code switch
    {
        "scrollback"=>L("历史容量必须为 0–256 MiB 的整数。","Enter a whole history budget from 0 to 256 MiB."),"notification_seconds"=>L("输入 1–3600 的整数秒。","Enter whole seconds from 1 to 3600."),"terminal_preferences"=>L("请检查历史容量与通知阈值。","Check history capacity and notification threshold."),"font_unavailable"=>L("此等宽字体未安装，终端暂用 Consolas。请选择本机可用字体。","This monospace font is unavailable; the terminal uses Consolas. Choose an installed font."),"font_size"=>L("字号必须为 10–32 的数字。","Enter a font size from 10 to 32."),"font"=>L("请选择支持的字体。","Choose a supported font."),"name"=>L("名称不能为空，最多 64 个字符。","Enter a name of up to 64 characters."),"executable"=>L("请选择存在的程序完整路径。","Choose an existing executable using its full path."),"directory"=>L("请选择存在的启动目录完整路径。","Choose an existing starting directory using its full path."),"arguments"=>L("最多 128 个参数，每项最多 4000 个字符，不含空字符。","Use up to 128 arguments, each at most 4000 characters without nulls."),"payload"=>L("此 Shell 配置过大，请缩短参数。","This shell profile is too large. Shorten its arguments."),"shortcut_duplicate"=>L("此快捷键已被其他操作使用。","This shortcut is used by another action."),"shortcut"=>L("使用 Ctrl＋字母/Tab，可组合 Shift/Alt；保留终端 Ctrl+C/V。","Use Ctrl plus a letter/Tab, optionally Shift/Alt; keep terminal Ctrl+C/V."),"profile_in_use"=>L("运行中的布局使用了已移除的 Shell 配置，请重新载入并保留该项。","A removed profile is used by a live workspace. Reload and retain it."),"default_profile"=>L("请选择有效的默认 Shell。","Choose a valid default shell."),"profile_count"=>L("请保留 1–16 个 Shell 配置。","Keep 1–16 shell profiles."),_=>L("请检查配置与当前会话引用。","Check the configuration and current session references.")
    };
}
