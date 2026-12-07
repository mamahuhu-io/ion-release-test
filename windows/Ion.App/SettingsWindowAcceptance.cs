using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;
sealed partial class SettingsWindow
{
    internal void SelectAcceptance(int index)=>Select(index);
    internal TerminalThemePicker ThemePickerAcceptance=>theme;
    internal IReadOnlyDictionary<string,TextBox> ShortcutsAcceptance=>shortcutInputs;
    internal int SectionCountAcceptance=>pages.Count;
    internal bool CanSaveAcceptance=>save.IsEnabled;
    internal bool CompactAcceptance=>compact.Visibility==Microsoft.UI.Xaml.Visibility.Visible;
    internal void ResizeAcceptance(double width,double height){double scale=surface.XamlRoot.RasterizationScale;window.AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(width*scale),(int)(height*scale)));}
    internal Task<bool> SaveAcceptance()=>Save();
    internal static async Task InvokeDialogAcceptance(ContentDialog dialog,string name)
    {
        var until=DateTime.UtcNow.AddSeconds(5);Button? button=null;
        while(DateTime.UtcNow<until){button=SSHFormPresentation.Find<Button>(dialog).FirstOrDefault(b=>b.Name==name&&b.IsLoaded);if(button!=null)break;await Task.Delay(30);}
        if(button==null)throw new Exception("Dialog action did not load: "+name);
        ((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
    }
    internal async Task<T> DialogAcceptance<T>(string buttonName,Func<Task<T>> action)
    {
        Exception? failure=null;var previous=DialogObserver;
        DialogObserver=dialog=>dialog.Opened+=async(_,_)=>{try{await InvokeDialogAcceptance(dialog,buttonName);}catch(Exception ex){failure=ex;dialog.Hide();}};
        try{var result=await action();if(failure!=null)throw failure;return result;}finally{DialogObserver=previous;}
    }
    internal async Task DialogAcceptance(string buttonName,Func<Task> action)=>await DialogAcceptance(buttonName,async()=>{await action();return true;});
    internal async Task DiscardAcceptance()=>await DialogAcceptance("SecondaryButton",RequestClose);
}
