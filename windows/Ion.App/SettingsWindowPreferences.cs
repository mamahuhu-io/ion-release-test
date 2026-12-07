using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SettingsWindow
{
    readonly List<Action> preferenceBindings=[];
    void Toggle(StackPanel group,string title,string detail,Func<bool> get,Action<bool> set,string key)
    {
        var input=new ToggleSwitch{OnContent=L("开","On"),OffContent=L("关","Off"),IsOn=get()};
        input.Toggled+=(_,_)=>{if(!binding){set(input.IsOn);Check();}};preferenceBindings.Add(()=>input.IsOn=get());Row(group,title,detail,input,key);
    }
    void Choice(StackPanel group,string title,string detail,string[] values,string[] labels,Func<string> get,Action<string> set,string key)
    {
        var input=new ComboBox{ItemsSource=labels,SelectedIndex=Array.IndexOf(values,get())};
        input.SelectionChanged+=(_,_)=>{if(!binding&&input.SelectedIndex>=0){set(values[input.SelectedIndex]);Check();}};preferenceBindings.Add(()=>input.SelectedIndex=Array.IndexOf(values,get()));Row(group,title,detail,input,key);
    }
    void Number(StackPanel group,string title,string detail,uint min,uint max,Func<uint> get,Action<uint> set,string key)
    {
        var input=new NumberBox{Minimum=min,Maximum=max,Value=get(),ValidationMode=NumberBoxValidationMode.Disabled,SpinButtonPlacementMode=NumberBoxSpinButtonPlacementMode.Compact};
        input.RegisterPropertyChangedCallback(NumberBox.TextProperty,(_,_)=>{if(!binding){set(uint.TryParse(input.Text,out var value)?value:uint.MaxValue);Check();}});preferenceBindings.Add(()=>input.Value=get());Row(group,title,detail,input,key);
    }
    void BuildPreferences(StackPanel general,StackPanel appearance,StackPanel terminal)
    {
        var notifications=Group(general,L("通知与关闭","Notifications and closing"));
        Toggle(notifications,L("命令完成提醒","Command completion alert"),L("基于可靠 Shell 完成事件；仅在此终端未获得输入焦点时提醒。cmd 完整状态暂不支持。","Uses reliable shell completion events when this terminal has no input focus. Full cmd status is not supported."),()=>draft.Terminal.CommandNotifications,v=>draft.Terminal=draft.Terminal with{CommandNotifications=v},"completion");
        Number(notifications,L("最短运行时间（秒）","Minimum duration (seconds)"),L("1–3600；短命令不提醒。","1–3600; skips short commands."),1,3600,()=>draft.Terminal.CommandNotificationSeconds,v=>draft.Terminal=draft.Terminal with{CommandNotificationSeconds=v},"notificationSeconds");
        string[] effects=["attention","sound","both"];string[] effectLabels=[L("任务栏闪烁","Taskbar attention"),L("提示音","Sound"),L("闪烁及提示音","Attention and sound")];
        Choice(notifications,L("完成提醒效果","Completion alert effect"),L("使用 Windows 任务栏及系统提示音；系统通知横幅另做原生验证。","Uses the Windows taskbar and system sound. System toast delivery requires separate native validation."),effects,effectLabels,()=>draft.Terminal.CommandNotificationAction,v=>draft.Terminal=draft.Terminal with{CommandNotificationAction=v},"notificationAction");
        Choice(notifications,L("终端响铃","Terminal bell"),L("响应 BEL；连续响铃会合并，避免频繁打扰。","Responds to BEL; repeated bells are rate limited."),["off",..effects],[L("关闭","Off"),..effectLabels],()=>draft.Terminal.Bell,v=>draft.Terminal=draft.Terminal with{Bell=v},"bell");
        Choice(notifications,L("关闭会话时确认","Confirm closing sessions"),L("文件任务、保险库及未保存草稿始终保留保护。无法可靠检测命令的 Shell 会确认运行中的会话。","File tasks, vaults and unsaved drafts always retain protection. Shells without reliable command status confirm running sessions."),["always","command","never"],[L("运行中的会话","Running sessions"),L("正在执行命令","Running commands"),L("不确认会话","Do not confirm sessions")],()=>draft.Terminal.ConfirmClose,v=>draft.Terminal=draft.Terminal with{ConfirmClose=v},"confirmClose");
        var cursor=Group(appearance,L("光标","Cursor"));
        Choice(cursor,L("默认形状","Default shape"),L("终端程序可覆盖默认值；不重启会话。","Terminal applications can override this default; sessions stay open."),["block","bar","underline"],[L("方块","Block"),L("竖线","Bar"),L("下划线","Underline")],()=>draft.Appearance.CursorStyle,v=>{draft.Appearance=draft.Appearance with{CursorStyle=v};theme.ConfigureCursor(v);},"cursorStyle");
        Choice(cursor,L("闪烁","Blink"),L("跟随终端模式，或强制开启/关闭；未获得焦点时隐藏光标。","Follow terminal mode, or force on/off. The cursor is hidden without input focus."),["terminal","on","off"],[L("跟随终端","Follow terminal"),L("开启","On"),L("关闭","Off")],()=>draft.Appearance.CursorBlink,v=>draft.Appearance=draft.Appearance with{CursorBlink=v},"cursorBlink");
        var background=Group(appearance,L("背景效果","Background effects"));background.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(L("当前使用清晰不透明背景。原生透明与模糊需要同时打通终端合成表面和窗口底层，尚未开放；不会将文字或整个界面一起变透明。","Uses a clear opaque background. Native opacity and blur require the terminal composition surface and window backdrop to work together and are not yet exposed."),true)});
        var input=Group(terminal,L("输入与剪贴板","Input and clipboard"));
        Toggle(input,L("输入时隐藏鼠标指针","Hide pointer while typing"),L("移动鼠标后恢复，不影响终端选择与拖动。","Restored on pointer movement; selection and dragging remain available."),()=>draft.Terminal.HidePointerWhileTyping,v=>draft.Terminal=draft.Terminal with{HidePointerWhileTyping=v},"hidePointer");
        Toggle(input,L("选中后复制","Copy on selection"),L("完成拖动选择时复制；手动复制始终可用。","Copies when drag selection finishes; manual copy remains available."),()=>draft.Terminal.CopyOnSelect,v=>draft.Terminal=draft.Terminal with{CopyOnSelect=v},"copyOnSelect");
        Toggle(input,L("粘贴保护","Paste protection"),L("粘贴多行或控制字符前确认；始终保留 16 KiB 大小限制和终端括号粘贴协议。","Confirms multiline/control-character paste; always retains the 16 KiB bound and bracketed paste protocol."),()=>draft.Terminal.PasteProtection,v=>draft.Terminal=draft.Terminal with{PasteProtection=v},"pasteProtection");
        foreach(bool read in new[]{true,false})Choice(input,read?L("程序读取剪贴板","Application clipboard read"):L("程序写入剪贴板","Application clipboard write"),L("适用于 OSC 52，包含远程程序；与主动复制粘贴分开。询问只在当前终端前台时出现。","OSC 52, including remote programs; separate from manual copy/paste. Prompts appear only in the foreground terminal."),["deny","ask","allow"],[L("拒绝","Deny"),L("每次询问","Ask each time"),L("允许","Allow")],()=>read?draft.Terminal.ClipboardRead:draft.Terminal.ClipboardWrite,v=>draft.Terminal=read?draft.Terminal with{ClipboardRead=v}:draft.Terminal with{ClipboardWrite=v},read?"clipboardRead":"clipboardWrite");
        var history=Group(terminal,L("滚动历史","Scrollback"));
        Number(history,L("每个终端容量（MiB）","Capacity per terminal (MiB)"),L("0–256，0 不保留历史。仅新会话生效；预算不含当前屏幕及最小分配。","0–256; 0 disables history. New sessions only; excludes the active screen and minimum allocation."),0,256,()=>draft.Terminal.ScrollbackMiB,v=>draft.Terminal=draft.Terminal with{ScrollbackMiB=v},"scrollback");
        var integration=Group(terminal,L("Shell 与目录","Shell and directory"));
        integration.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(L("PowerShell：命令状态、目录、SSH/SFTP 桥接。cmd：目录上报；完整执行状态仍待专项。集成仅注入当前子进程，不修改用户 Shell 配置。SSH/SFTP 桥接始终保留。","PowerShell: command status, directory and SSH/SFTP bridge. cmd: directory reports; full execution status remains separate. Integration is child-process only. The SSH/SFTP bridge is retained."),true)});
        Toggle(integration,L("命令标题与忙碌状态","Command titles and activity"),L("关闭仅隐藏命令标题与转圈，目录与文件跟随继续工作。","Turning this off hides command titles/activity; directory reports and file following remain active."),()=>draft.Terminal.CommandTitles,v=>draft.Terminal=draft.Terminal with{CommandTitles=v},"commandTitles");
        Toggle(integration,L("新页签继承本地目录","Inherit local directory in new tabs"),L("仅信任存在的本机文件目录；远端目录不作为本地目录。失败时使用 Shell 配置。","Existing local file directories only; never remote paths. Falls back to the shell profile."),()=>draft.Terminal.InheritTabDirectory,v=>draft.Terminal=draft.Terminal with{InheritTabDirectory=v},"inheritTab");
        Toggle(integration,L("新分屏继承本地目录","Inherit local directory in splits"),L("本地分屏继承目录；远程分屏保持原有重连方式。","Local splits inherit directories; remote splits retain reconnection behavior."),()=>draft.Terminal.InheritSplitDirectory,v=>draft.Terminal=draft.Terminal with{InheritSplitDirectory=v},"inheritSplit");
        integration.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(L("当前主窗口没有独立的新窗口创建流程，因此不显示无效的新窗口目录开关。字体回退列表和本机身份解锁另做专项。","There is no separate new-window creation flow. Font fallback lists and local identity unlock remain separate tasks."),true)});
    }
    void CheckDiskSettings()
    {
        try{var disk=store.ReadForReload(live());var errors=new SettingsDraft(disk.Value).Validate(live(),usedProfiles());Report(errors.Count==0?L("磁盘配置可读取，字段与当前会话引用有效。未应用配置，草稿保持不变。","On-disk settings are readable; fields and active session references are valid. Nothing was applied; the draft is unchanged."):L("磁盘配置有无效字段或会话引用。请检查配置文件；草稿保持不变。","On-disk settings contain invalid fields or active session references. Check the file; the draft is unchanged."));}
        catch{Report(L("无法安全读取磁盘配置，请检查 JSON、版本与文件权限。原文件和草稿保留。","Could not safely read on-disk settings. Check JSON, version and file access. The original file and draft are retained."));}
    }
    async Task ExportPreferences()
    {
        if(busy||presenting)return;
        pickerState(true);
        try{var picker=new FileSavePicker{SuggestedFileName="ion-effective-preferences"};picker.FileTypeChoices.Add("JSON",new List<string>{".json"});WinRT.Interop.InitializeWithWindow.Initialize(picker,WinRT.Interop.WindowNative.GetWindowHandle(window));var file=await picker.PickSaveFileAsync();if(file!=null){await File.WriteAllTextAsync(file.Path,SettingsExport.Create(live()));Report(L("已导出当前生效偏好，不包含 Shell 参数、会话与保险库凭据。","Exported active preferences, excluding shell arguments, sessions and vault credentials."));}}
        catch{Report(L("导出失败，请检查目标文件权限。","Export failed. Check destination file access."));}finally{pickerState(false);}
    }
}
