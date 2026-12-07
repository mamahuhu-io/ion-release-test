using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    internal async Task<int> CheckImport()
    {
        int checks=0;Exception? failure=null;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(20);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(30);}if(!ready())throw new Exception("Import UI timeout");}
        static void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        string file=Path.Combine(externalHome!,"import-config");string content="Host A2\n HostName retained.invalid\nHost imported\n HostName imported.invalid\nHost unsupported\n RemoteCommand unsupported\n";File.WriteAllText(file,content);
        DialogObserver=d=>d.Opened+=async(_,_)=>{try
        {
            await Wait(()=>Find<ListView>(d).Any());var items=Find<ListView>(d).Single();Check(items.Items.OfType<SSHImportRow>().Count(r=>r.Conflict)==1&&items.SelectedItems.OfType<SSHImportRow>().Single().Alias=="imported","preview shows conflicts and selects only new hosts");
            Check(!d.IsPrimaryButtonEnabled,"ignored directives require explicit review acknowledgement");Find<CheckBox>(d).Single(c=>c.Name=="ImportAcknowledgement").IsChecked=true;await Wait(()=>d.IsPrimaryButtonEnabled);Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));
        }catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        await ImportHosts(file);if(failure!=null)throw failure;var imported=await vault.CatalogAsync();Check(imported.Entries.Any(r=>r.Alias=="imported")&&imported.Entries.Single(r=>r.Alias=="A2").Connection.Hostname=="vault.invalid","confirmed import retains conflicting original host");Check(File.ReadAllText(file)==content,"import leaves external source file unchanged");
        File.WriteAllText(file,"Host changed\n HostName changed.invalid\n");var before=await vault.CatalogAsync();
        DialogObserver=d=>d.Opened+=async(_,_)=>{try{await Wait(()=>Find<Button>(d).Any(b=>b.Name=="PrimaryButton"));File.AppendAllText(file,"# edited after preview\n");Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));await Wait(()=>d.IsPrimaryButtonEnabled&&Find<TextBlock>(d).Any(t=>t.Text.Contains("Source config changed")));Check(ReferenceEquals(activeDialog,d),"changed source keeps preview open without applying it");Click(Find<Button>(d).First(b=>b.Name=="CloseButton"&&b.Content as string==d.CloseButtonText));}catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        await ImportHosts(file);if(failure!=null)throw failure;Check((await vault.CatalogAsync()).Revision==before.Revision,"failed source recheck and cancellation write nothing");return checks;
    }
}
