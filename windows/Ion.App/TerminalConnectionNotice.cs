using Ion.Platform;
using Ion.Platform.SSHBridge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
namespace Ion.App;
sealed partial class TerminalView
{
    readonly InfoBar connectionNotice=new(){IsClosable=true,IsOpen=false,Visibility=Visibility.Collapsed,Severity=InfoBarSeverity.Warning,VerticalAlignment=VerticalAlignment.Top,HorizontalAlignment=HorizontalAlignment.Stretch,Margin=new Thickness(8),MaxWidth=620};
    readonly Button connectionDetails=new();readonly TextBlock connectionDetailsText=new(){TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,MaxWidth=400};
    Exception? reportedConnectionFailure;SSHConnectionIssue? connectionIssue;long noticeGeneration;
    internal InfoBar ConnectionNotice=>connectionNotice;
    void InitializeConnectionNotice(){connectionDetails.Flyout=new Flyout{Content=connectionDetailsText};connectionNotice.ActionButton=connectionDetails;Canvas.SetZIndex(connectionNotice,10);Children.Add(connectionNotice);connectionNotice.RegisterPropertyChangedCallback(InfoBar.IsOpenProperty,(_,_)=>connectionNotice.Visibility=connectionNotice.IsOpen?Visibility.Visible:Visibility.Collapsed);connectionNotice.Closed+=(_,_)=>connectionIssue=null;}
    void RefreshConnectionNotice(){if(connectionIssue!=null){connectionNotice.Title=connectionIssue.Title(settings.Language);connectionNotice.Message=connectionIssue.Message(settings.Language);connectionDetails.Content=UILanguage.Legacy("详情","Details",settings.Language);connectionDetailsText.Text=UILanguage.Legacy("错误代码：","Error code: ",settings.Language)+connectionIssue.Code+"\n"+(connectionIssue.Diagnostic??"");}}
    internal void ReportConnectionError(Exception error,string alias)
    {if(disposed)return;connectionIssue=SSHConnectionErrors.Describe(error,alias);RefreshConnectionNotice();connectionNotice.IsOpen=true;}
    async Task<SSHSession> ConnectWithNotice(SSHBridgeTarget target,CancellationToken token,Func<SSHBridgeTarget,CancellationToken,Task<SSHSession>> connect)
    {
        long generation=Interlocked.Increment(ref noticeGeneration);DispatcherQueue.TryEnqueue(()=>{if(!disposed&&generation==noticeGeneration){connectionNotice.IsOpen=false;connectionIssue=null;}});
        try{return await connect(target,token).ConfigureAwait(false);}
        catch(Exception ex){DispatcherQueue.TryEnqueue(()=>{if(!disposed&&generation==noticeGeneration)ReportConnectionError(ex,target.Alias);});throw;}
    }
}
