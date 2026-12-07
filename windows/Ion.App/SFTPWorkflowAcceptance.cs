using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using System.Security.Cryptography;

namespace Ion.App;

public partial class App
{
    async Task WorkflowAcceptance()
    {
        SSHSession? session=null;
        try
        {
            await Task.Delay(500);UILanguage.Current="en-US";int checks=0;Exception? observerFailure=null;
            void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;paths.Log("ux2b-check",new{name});}
            static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
            async Task Wait(Func<bool> condition,string name){var until=DateTime.UtcNow.AddSeconds(45);while(!condition()&&DateTime.UtcNow<until){if(observerFailure!=null)throw observerFailure;await Task.Delay(30);}if(!condition())throw new Exception(name);}
            static void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
            session=new([new SSHHost{Connection=new(){Alias="PUBLIC-workflow",Hostname="127.0.0.1",Port=22324,User="slow-transfer"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready;
            var queue=transferRegistry.GetQueue(session,paths.Data);string source=Path.Combine(paths.Data,"中文 目录"),remote="/uploads/ux2-ui-"+Guid.NewGuid().ToString("N");Directory.CreateDirectory(Path.Combine(source,"empty"));File.WriteAllText(Path.Combine(source,"child.txt"),"PUBLIC CHILD");Task<SFTPBatchResult>? accepted=null;
            Action<ContentDialog?> Submit(bool conflict)=>d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<TextBlock>(d).Any(t=>t.Text.StartsWith("Preview ready:")),"preview ready");Check(Find<ListView>(d).Single().Items.Count>=3,"recursive/sync preview renders full plan in a virtual list");if(conflict){Check(!d.IsPrimaryButtonEnabled,"conflicting preview defaults to no submission");Find<ComboBox>(d).Single().SelectedIndex=2;}await Wait(()=>d.IsPrimaryButtonEnabled,"confirm enabled");Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){observerFailure=ex;d.Hide();}};};
            await SFTPWorkflowUI.Review(root.XamlRoot,root.RequestedTheme,session,queue,[new(source,remote)],true,false,CancellationToken.None,()=>true,work=>accepted=work,Submit(false));if(observerFailure!=null)throw observerFailure;
            Check(accepted!=null&&(await accepted).Completed==1,"recursive review hands accepted work to application queue");
            File.WriteAllText(Path.Combine(source,"child.txt"),"PUBLIC CHANGED");accepted=null;
            await SFTPWorkflowUI.Review(root.XamlRoot,root.RequestedTheme,session,queue,[new(source,remote)],true,true,CancellationToken.None,()=>true,work=>accepted=work,Submit(true));if(observerFailure!=null)throw observerFailure;
            Check(accepted!=null&&(await accepted).Completed==1,"sync review applies explicit keep-both policy");Check((await session.PreviewTextAsync(remote+"/child.txt")).Text=="PUBLIC CHILD","sync keeps original destination contents");
            using(var cancelled=new CancellationTokenSource())
            {
                int before=transferRegistry.Snapshot().Batches.Length;
                try{await SFTPWorkflowUI.Review(root.XamlRoot,root.RequestedTheme,session,queue,[new(source,remote)],true,false,cancelled.Token,()=>false,_=>throw new Exception("Stale context submitted"),d=>{if(d!=null)d.Opened+=(_,_)=>cancelled.Cancel();});}catch(OperationCanceledException){}
                Check(transferRegistry.Snapshot().Batches.Length==before,"cancelled/stale preview submits no batch");
            }
            string large=Path.Combine(paths.Data,"PUBLIC-large.bin"),target="/uploads/ux2-large-"+Guid.NewGuid().ToString("N");File.WriteAllBytes(large,RandomNumberGenerator.GetBytes(4*1024*1024));await queue.EnqueueAsync(true,large,target,"seed");await queue.Snapshot.Last().Transfer.Result;
            string local=Path.Combine(paths.Data,"PUBLIC-resumed.bin");await queue.EnqueueAsync(false,local,target,"cancel for recovery");var partial=queue.Snapshot.Last().Transfer;await Wait(()=>partial.Progress.Bytes>=65536&&!partial.Result.IsCompleted,"partial download");partial.Cancel();try{await partial.Result;}catch(OperationCanceledException){}
            string record=partial.Progress.JournalPath!;
            await SFTPWorkflowUI.Recover(root.XamlRoot,root.RequestedTheme,session,queue,paths.Data,CancellationToken.None,_=>{},d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<ListView>(d).Any(),"recovery list rendered");var list=Find<ListView>(d).Single();await Wait(()=>list.Items.OfType<SFTPRecoveryCandidate>().Any(c=>c.RecordPath==record),"candidate loaded");list.SelectedItem=list.Items.OfType<SFTPRecoveryCandidate>().Single(c=>c.RecordPath==record);Check(d.IsPrimaryButtonEnabled,"recovery candidate selection enables explicit validation");Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){observerFailure=ex;d.Hide();}};});if(observerFailure!=null)throw observerFailure;
            var recovered=queue.Snapshot.Last().Transfer;var restored=await recovered.Result;Check(restored.ResumedBytes>0&&SHA256.HashData(File.ReadAllBytes(local)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(large))),"recovery dialog resumes verified fragment and whole-file content");
            var json=System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(record))!;json["progress"]!["Phase"]="OutcomeUnknown";File.WriteAllText(record,json.ToJsonString());int tasks=transferRegistry.Snapshot().Tasks.Length;
            await SFTPWorkflowUI.Recover(root.XamlRoot,root.RequestedTheme,session,queue,paths.Data,CancellationToken.None,_=>{},d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<ListView>(d).Any(),"recovery list rendered");var list=Find<ListView>(d).Single();await Wait(()=>list.Items.OfType<SFTPRecoveryCandidate>().Any(c=>c.RecordPath==record),"uncertain candidate loaded");list.SelectedItem=list.Items.OfType<SFTPRecoveryCandidate>().Single(c=>c.RecordPath==record);Check(!d.IsPrimaryButtonEnabled,"uncertain outcome disables direct recovery");d.Hide();}catch(Exception ex){observerFailure=ex;d.Hide();}};});if(observerFailure!=null)throw observerFailure;
            Check(transferRegistry.Snapshot().Tasks.Length==tasks,"dismissing recovery creates no task");
            await transferRegistry.RetireAsync(session);session.Dispose();await session.Completion;Check(SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSessions==0,"workflow UI releases all protocol resources");paths.Log("ux2b-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("ux2b-acceptance",new{passed=false,error=ex.ToString()});await transferRegistry.DisposeAsync();session?.Dispose();if(session!=null)await session.Completion;closeApproved=true;window.Close();}
    }
}
