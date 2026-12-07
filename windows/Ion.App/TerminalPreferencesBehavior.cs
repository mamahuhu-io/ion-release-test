using System.Runtime.InteropServices;
using System.Text;
using Ion.NativeBridge;
using Ion.Platform;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed class TypingPanel:SwapChainPanel
{
    readonly InputSystemCursor normal=InputSystemCursor.Create(InputSystemCursorShape.IBeam);
    readonly InputCursor invisible=TransparentPointer.Create();
    bool hidden,over;
    public TypingPanel(){ProtectedCursor=normal;PointerEntered+=(_,_)=>over=true;PointerExited+=(_,_)=>{over=false;Typing(false);};}
    internal void EnterForAcceptance()=>over=true;
    internal bool Hidden=>hidden&&ProtectedCursor!=null&&ProtectedCursor.GetType()==invisible.GetType();
    public void Typing(bool value){value=value&&over;if(value==hidden)return;hidden=value;ProtectedCursor=value?invisible:normal;}
    public void ReleaseCursor(){Typing(false);ProtectedCursor=null;invisible.Dispose();normal.Dispose();}
}
// XAML owns the pointer update on its input thread. A transparent native cursor
// avoids thread display-count races and is scoped to the terminal element.
static class TransparentPointer
{
    [DllImport("user32.dll",SetLastError=true)] static extern nint CreateCursor(nint instance,int x,int y,int width,int height,byte[] andMask,byte[] xorMask);
    [DllImport("user32.dll")] static extern bool DestroyCursor(nint cursor);
    [DllImport("combase.dll",CharSet=CharSet.Unicode)] static extern int WindowsCreateString(string text,uint length,out nint value);
    [DllImport("combase.dll")] static extern int WindowsDeleteString(nint value);
    [DllImport("combase.dll")] static extern int RoGetActivationFactory(nint name,ref Guid iid,out nint factory);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateFromCursor(nint factory,nint cursor,out nint result);
    public static InputCursor Create()
    {
        byte[] andMask=Enumerable.Repeat((byte)255,128).ToArray(),xorMask=new byte[128];
        nint cursor=CreateCursor(0,0,0,32,32,andMask,xorMask);if(cursor==0)throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        nint name=0,factory=0,result=0;
        try
        {
            const string runtime="Microsoft.UI.Input.InputCursor";Marshal.ThrowExceptionForHR(WindowsCreateString(runtime,(uint)runtime.Length,out name));
            var iid=new Guid("ac6f5065-90c4-46ce-beb7-05e138e54117");Marshal.ThrowExceptionForHR(RoGetActivationFactory(name,ref iid,out factory));
            nint method=Marshal.ReadIntPtr(Marshal.ReadIntPtr(factory),6*IntPtr.Size);var create=Marshal.GetDelegateForFunctionPointer<CreateFromCursor>(method);
            Marshal.ThrowExceptionForHR(create(factory,cursor,out result));return WinRT.MarshalInspectable<InputCursor>.FromAbi(result);
        }
        finally{if(result!=0)Marshal.Release(result);if(factory!=0)Marshal.Release(factory);if(name!=0)WindowsDeleteString(name);DestroyCursor(cursor);}
    }
}

static class TerminalAlerts
{
    public static nint Window;
    public static bool WindowActive=true;
    internal static Action<string>? AcceptanceObserver;
    [StructLayout(LayoutKind.Sequential)] struct FlashInfo{public uint Size;public nint Window;public uint Flags,Count,Timeout;}
    [DllImport("user32.dll")] static extern bool FlashWindowEx(ref FlashInfo value);
    [DllImport("user32.dll")] static extern bool MessageBeep(uint type);
    public static void Send(string action)
    {
        if(action!="off")AcceptanceObserver?.Invoke(action);
        if(action is "sound" or "both")MessageBeep(0);
        if(action is "attention" or "both" && Window!=0){var info=new FlashInfo{Size=(uint)Marshal.SizeOf<FlashInfo>(),Window=Window,Flags=2,Count=3};FlashWindowEx(ref info);}
    }
}
sealed partial class TerminalView
{
    long lastTyped,lastBell,lastPermission;
    bool lastCursorOn=true,clipboardBusy,pasteBusy;
    internal ShellProfile InheritedProfile(ShellProfile target)
    {
        string? path=TerminalPreferences.LocalDirectory(metadata.Pwd,IsRemote);
        return path==null?target:target with{Directory=path};
    }
    void Typed(){lastTyped=Environment.TickCount64;dirty=true;if(settings.Terminal.HidePointerWhileTyping&&!dragging)panel.Typing(true);}
    internal Action<ContentDialog>? ClipboardDialogObserver;
    async Task<bool> ClipboardConfirm(string title,string description)
    {
        if(disposed||!viewActive||!focused||!TerminalAlerts.WindowActive||XamlRoot==null)return false;
        var dialog=new ContentDialog{XamlRoot=XamlRoot,RequestedTheme=RequestedTheme,Title=title,Content=description,PrimaryButtonText=L("允许这一次","Allow once"),CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Close};
        ClipboardDialogObserver?.Invoke(dialog);
        try{return await AccessibleUI.ShowAsync(dialog)==ContentDialogResult.Primary&&!disposed;}catch{return false;}
    }
    async Task PasteFromClipboard()
    {
        if(pasteBusy)return;pasteBusy=true;
        try
        {
            var content=Clipboard.GetContent();if(!content.Contains(StandardDataFormats.Text))return;
            string text=await content.GetTextAsync();if(disposed)return;
            if(Encoding.UTF8.GetByteCount(text)>16000){InputFeedback(L("粘贴内容超过 16 KiB 限制。","Paste exceeds the 16 KiB limit."));return;}
            if(settings.Terminal.PasteProtection&&TerminalPreferences.NeedsPasteConfirmation(text)&&!await ClipboardConfirm(L("确认粘贴？","Confirm paste?"),L("内容含多行或控制字符，可能立即执行命令。仅在信任内容时继续。","The text contains multiple lines or control characters and may execute commands immediately. Continue only if you trust it.")))return;
            if(disposed)return;Typed();terminal.Input(new{kind="paste",text});
        }
        catch{if(!disposed)InputFeedback(L("无法读取剪贴板，请重试。","Could not read the clipboard. Retry."));}
        finally{pasteBusy=false;}
    }
    void ProcessHostEvents(TerminalMetadata next)
    {
        if(next.Bells!=metadata.Bells&&Environment.TickCount64-lastBell>1000){lastBell=Environment.TickCount64;TerminalAlerts.Send(settings.Terminal.Bell);}
        if(next.Commands!=metadata.Commands&&settings.Terminal.CommandNotifications&&(!focused||!viewActive||!TerminalAlerts.WindowActive)&&next.CommandDurationMs>=settings.Terminal.CommandNotificationSeconds*1000L)TerminalAlerts.Send(settings.Terminal.CommandNotificationAction);
        string[] requests=terminal.DrainEvents();
        // No unbounded queue or stacked permission dialogs on hostile output.
        if(requests.Length==0)return;
        if(clipboardBusy){foreach(string request in requests)if(request=="?")try{terminal.Reply(Encoding.ASCII.GetBytes("\u001b]52;c;\a"));}catch{}return;}
        clipboardBusy=true;_ = HandleClipboardRequests(requests);
    }
    async Task HandleClipboardRequests(string[] requests)
    {
        try
        {
            foreach(string payload in requests)
            {
                if(disposed)return;
                bool read=payload=="?";string policy=read?settings.Terminal.ClipboardRead:settings.Terminal.ClipboardWrite;
                bool allow=policy=="allow";
                if(policy=="ask"&&Environment.TickCount64-lastPermission>=2000)
                {
                    lastPermission=Environment.TickCount64;
                    allow=await ClipboardConfirm(read?L("终端程序请求读取剪贴板","Terminal application requests clipboard access"):L("终端程序请求写入剪贴板","Terminal application requests to replace clipboard text"),L("请求可能来自远程机器。这次允许只对本次请求有效。","The request may come from a remote machine. Allowing applies only to this request."));
                }
                if(disposed)return;
                if(read)
                {
                    string text="";
                    if(allow){var content=Clipboard.GetContent();if(content.Contains(StandardDataFormats.Text))text=await content.GetTextAsync();if(Encoding.UTF8.GetByteCount(text)>16000)text="";}
                    if(!disposed)terminal.Reply(Encoding.ASCII.GetBytes("\u001b]52;c;"+Convert.ToBase64String(Encoding.UTF8.GetBytes(text))+"\a"));
                }
                else if(allow)
                {
                    byte[] bytes;try{bytes=Convert.FromBase64String(payload);}catch(FormatException){continue;}
                    if(bytes.Length>16000)continue;
                    string text;try{text=new UTF8Encoding(false,true).GetString(bytes);}catch(DecoderFallbackException){continue;}
                    var data=new DataPackage();data.SetText(text);Clipboard.SetContent(data);Clipboard.Flush();
                }
            }
        }
        catch{if(!disposed)InputFeedback(L("剪贴板请求未完成，终端会话继续运行。","Clipboard request did not complete. The terminal session remains running."));}
        finally{clipboardBusy=false;}
    }
}
