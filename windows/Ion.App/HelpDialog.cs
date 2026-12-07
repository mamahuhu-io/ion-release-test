using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;

namespace Ion.App;

public partial class App
{
    async Task ShowHelp() => await ShowDocument(T("Ion 离线帮助", "Ion offline help"), UILanguage.Text("help.body"));
    async Task ShowDiagnostics() => await ShowDocument(T("诊断信息（仅显示，复制前可检查）", "Diagnostics (review before copying)"), Diagnostics.Snapshot(tabs.TabItems.Count, Workspaces.Sum(w => w.Count), readOnly));
    async Task ShowDocument(string title, string text)
    {
        if(dialogOpen || closing)return;dialogOpen=true;
        try
        {
            var content=new TextBox{IsReadOnly=true,AcceptsReturn=true,Text=text,MinHeight=300,TextWrapping=TextWrapping.Wrap,Width=Math.Max(180,Math.Min(700,root.XamlRoot.Size.Width-120))};
            AutomationProperties.SetName(content,title);
            var dialog=new ContentDialog{Title=title,XamlRoot=root.XamlRoot,RequestedTheme=root.RequestedTheme,CloseButtonText=T("关闭","Close"),Content=new ScrollViewer{Content=content,MaxHeight=Math.Max(160,root.XamlRoot.Size.Height-180)}};
            await PresentServicePage(dialog);
        }
        catch(Exception ex){paths.Log("document-open-failed",new{type=ex.GetType().Name});ShowError(T("无法打开文档。","Cannot open document."));}
        finally{dialogOpen=false;FocusSelected();}
    }
}
